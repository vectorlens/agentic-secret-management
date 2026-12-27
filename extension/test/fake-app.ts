import { randomUUID } from "node:crypto";
import { rmSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import type {
  AppToExtension,
  ExtensionToApp,
  Outcome,
  Request,
  SecretAnswer,
  SecretKind,
  Start,
  Verdict,
} from "../src/protocol.ts";
import { until } from "./until.ts";

type WithoutId<Message> = Message extends Start ? Omit<Message, "type" | "taskId"> : never;
export type Task = WithoutId<Start>;

/** What the person agreed to: which sites, and what 1Password holds for them. */
export type Consent = {
  sites: string[];
  secrets?: Partial<Record<SecretKind, string>>;
  /** Answers instead of the app's own rules, which hold for undefined; null means that no answer comes. */
  instead?: (request: Request) => SecretAnswer | Verdict | null | undefined;
};

export type Saved = { key: string; asked: boolean } | { twoFactor: string[] } | { recoveryCodes: string[] };

export type Run = {
  outcome: Promise<Outcome>;
  /** What reached 1Password, in order. */
  saved: Saved[];
  requests: Request[];
  /** Answers a request the way the app would, however late. */
  answer: (request: Request) => void;
};

type OpenTask = Run & { mode: Task["mode"]; consent: Consent; finish: (outcome: Outcome) => void };

export const HELLO: AppToExtension = { type: "hello", protocol: 1 };
const REFUSED: Verdict = { ok: false, declined: false, message: "Not allowed here" };

const frame = (message: AppToExtension): Buffer => {
  const body = Buffer.from(JSON.stringify(message));
  const length = Buffer.alloc(4);
  length.writeUInt32LE(body.length);
  return Buffer.concat([length, body]);
};

/** Calls back with each whole message. */
const readMessages = (input: Socket, receive: (message: ExtensionToApp) => void): void => {
  let buffered = Buffer.alloc(0);
  input.on("data", (chunk: Buffer) => {
    buffered = Buffer.concat([buffered, chunk]);
    while (buffered.length >= 4 && buffered.length >= 4 + buffered.readUInt32LE(0)) {
      const end = 4 + buffered.readUInt32LE(0);
      const message = JSON.parse(buffered.toString("utf8", 4, end)) as ExtensionToApp;
      buffered = buffered.subarray(end);
      receive(message);
    }
  });
};

/**
 * The app's side of docs/browser-protocol.md, with everything 1Password would hold given by the test.
 * `greeting` is its answer to the hello of the given connection, counted from 1.
 */
export const startFakeApp = async (socket: string, greeting: (time: number) => AppToExtension[] = () => [HELLO]) => {
  const connections: { socket: Socket; received: ExtensionToApp[] }[] = [];
  const tasks = new Map<string, OpenTask>();
  const finished = new Set<string>();

  const current = () => connections.find((connection) => !connection.socket.destroyed);
  const send = (message: AppToExtension): void => void current()?.socket.write(frame(message));

  const secretFor = (
    { mode, consent, saved, requests }: OpenTask,
    { kind, origin, submitsTo }: Extract<Request, { type: "needSecret" }>,
  ): SecretAnswer => {
    const wrong = [origin, submitsTo].find((address) => !consent.sites.includes(address));
    if (wrong !== undefined) return { status: "site_mismatch", address: wrong };
    const asked = (wanted: SecretKind) => requests.filter((one) => one.type === "needSecret" && one.kind === wanted).length;
    const isNewCode = saved.some((one) => "twoFactor" in one) && asked("otp") === 1;
    if (mode === "confirm" && (kind === "username" || asked(kind) > 1)) return { status: "absent" };
    if (kind === "otp" && mode !== "confirm" && asked("password") === 0 && !isNewCode) return { status: "absent" };
    const value = consent.secrets?.[kind];
    return value === undefined ? { status: "absent" } : { status: "value", value };
  };

  const verdictFor = ({ consent, saved }: OpenTask, request: Exclude<Request, { type: "needSecret" }>): Verdict => {
    if (!consent.sites.includes(request.origin)) return REFUSED;
    if (request.type === "captured") saved.push({ key: request.values[0]!, asked: request.confirm || request.values.length > 1 });
    if (request.type === "twoFactorSetup") saved.push({ twoFactor: request.candidates });
    if (request.type === "recoveryCodes") saved.push({ recoveryCodes: request.codes });
    return { ok: true };
  };

  const answer = (task: OpenTask, request: Request): void => {
    const { requestId } = request;
    const instead = task.consent.instead?.(request);
    if (instead === null) return;
    if (request.type === "needSecret") {
      send({ type: "secret", requestId, answer: (instead as SecretAnswer | undefined) ?? secretFor(task, request) });
    } else {
      send({ type: "verdict", requestId, verdict: (instead as Verdict | undefined) ?? verdictFor(task, request) });
    }
  };

  const receive = (message: ExtensionToApp): void => {
    if (message.type === "hello") return greeting(connections.length).forEach(send);
    const task = tasks.get(message.taskId);
    if (!task || finished.has(message.taskId)) throw new Error(`Unexpected ${message.type} for a task that is not open`);
    if (message.type === "finished") {
      finished.add(message.taskId);
      return task.finish(message.outcome);
    }
    task.requests.push(message);
    answer(task, message);
  };

  const server = createServer((connection) => {
    if (current()) return void connection.destroy();
    const received: ExtensionToApp[] = [];
    connections.push({ socket: connection, received });
    connection.on("error", () => connection.destroy());
    readMessages(connection, (message) => {
      received.push(message);
      receive(message);
    });
  });
  await new Promise<void>((resolve) => server.listen(socket, resolve));

  return {
    connections,
    send,
    /** Until the extension has said hello for the given time. */
    connected: (times = 1) => until(() => connections[times - 1]?.received.length, "the extension to say hello"),
    run: (task: Task, consent: Consent): Run => {
      const taskId = randomUUID();
      const { promise, resolve } = Promise.withResolvers<Outcome>();
      const outcome = promise.then((result) => {
        const told = JSON.stringify(result);
        for (const secret of [consent.secrets?.password, consent.secrets?.otp, ...open.saved.flatMap(secretsIn)]) {
          if (secret !== undefined && told.includes(secret)) throw new Error("The outcome gives a secret away");
        }
        return result;
      });
      const open: OpenTask = {
        outcome,
        saved: [],
        requests: [],
        mode: task.mode,
        consent,
        finish: resolve,
        answer: (request) => answer({ ...open, consent: { ...consent, instead: () => undefined } }, request),
      };
      tasks.set(taskId, open);
      send({ ...task, type: "start", taskId } as Start);
      return open;
    },
    disconnect: () => void current()?.socket.destroy(),
    quit: async (): Promise<void> => {
      for (const connection of connections) connection.socket.destroy();
      await new Promise((resolve) => server.close(resolve));
      rmSync(socket, { force: true });
    },
  };
};

export type FakeApp = Awaited<ReturnType<typeof startFakeApp>>;

const secretsIn = (saved: Saved): string[] =>
  "key" in saved ? [saved.key] : "twoFactor" in saved ? saved.twoFactor : saved.recoveryCodes;
