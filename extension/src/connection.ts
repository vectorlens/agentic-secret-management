import type { App } from "./app.ts";
import {
  type AppToExtension,
  type ExtensionToApp,
  type Outcome,
  PROTOCOL,
  type Refusal,
  type Request,
  type SecretAnswer,
  type Start,
  type Verdict,
} from "./protocol.ts";
import { createWaiting } from "./waiting.ts";

/** When the extension stops waiting. Longer than the app takes to answer, whatever happens there. */
const GIVE_UP_MS = {
  mayClick: 20_000,
  needSecret: 45_000,
  captured: 200_000,
  twoFactorSetup: 200_000,
  recoveryCodes: 200_000,
} satisfies Record<Request["type"], number>;
const HELLO_MS = 20_000;

const LATE = "Agentic Secret Management did not answer in time";
const LOST = "The connection to Agentic Secret Management ended";

const MAX_VALUES = 20;
const MAX_VALUE_BYTES = 8 * 1024;
const MAX_MESSAGE_LENGTH = 200;
/** Long enough for a last message to leave the browser. */
const BEFORE_RELOAD_MS = 1_000;

const refusal = (message: string): Verdict => ({ ok: false, declined: false, message });
const unknown = (message: string): Verdict => ({ ok: false, declined: false, unknown: true, message });

/** A page must not be able to fill a message beyond what the app accepts. */
const withinLimits = (values: string[]): string[] =>
  values.filter((value) => new TextEncoder().encode(value).length <= MAX_VALUE_BYTES).slice(0, MAX_VALUES);

const brief = (outcome: Outcome): Outcome =>
  "message" in outcome ? { ...outcome, message: outcome.message.slice(0, MAX_MESSAGE_LENGTH) } : outcome;

/** Runs one task. `ended` fires when the connection is gone and with it the right to go on. */
export type RunTask = (task: Start, app: App, ended: AbortSignal) => Promise<Outcome>;

export type Watcher = {
  onOpen: () => void;
  onRefused: (reason: Refusal) => void;
  onLost: () => void;
  /** Never comes while a task is running. */
  onReload: () => void;
};

type VerdictRequest = Exclude<Request, { type: "needSecret" }>;

/** One connection to the app, from `hello` to its end. Nothing in it outlives the port. */
export const openConnection = (port: chrome.runtime.Port, version: string, runTask: RunTask, watcher: Watcher): void => {
  const secrets = createWaiting<SecretAnswer>();
  const verdicts = createWaiting<Verdict>();
  const running = new Set<AbortController>();
  let phase: "greeting" | "open" | "ended" = "greeting";
  let reloadWanted = false;

  const end = (tell: () => void): void => {
    if (phase === "ended") return;
    phase = "ended";
    clearTimeout(greeting);
    for (const task of running) task.abort();
    secrets.settleAll({ status: "failed", message: LOST });
    verdicts.settleAll(unknown(LOST));
    port.disconnect();
    tell();
  };

  const send = (message: ExtensionToApp): void => {
    if (phase === "open") port.postMessage(message);
  };

  const appFor = (taskId: string): App => {
    const ask = (request: VerdictRequest): Promise<Verdict> => {
      if (phase !== "open") return Promise.resolve(unknown(LOST));
      const isSave = request.type !== "mayClick";
      const late = unknown(isSave ? `${LATE}, so it is not known whether this was saved in 1Password` : LATE);
      const reply = verdicts.wait(request.requestId, GIVE_UP_MS[request.type], late);
      send(request);
      return reply;
    };
    const about = (origin: string) => ({ requestId: crypto.randomUUID(), taskId, origin });
    return {
      askSecret: (kind, origin, submitsTo) => {
        if (phase !== "open") return Promise.resolve({ status: "failed", message: LOST });
        const request = { type: "needSecret", ...about(origin), kind, submitsTo } as const;
        const answer = secrets.wait(request.requestId, GIVE_UP_MS.needSecret, { status: "failed", message: LATE });
        send(request);
        return answer;
      },
      mayClick: (origin) => ask({ type: "mayClick", ...about(origin) }),
      storeKey: (origin, values, confirm) =>
        ask({ type: "captured", ...about(origin), values: withinLimits(values), confirm }),
      storeSetup: (origin, candidates) =>
        ask({ type: "twoFactorSetup", ...about(origin), candidates: withinLimits(candidates) }),
      storeRecoveryCodes: async (origin, codes) =>
        // Part of the codes saved as if they were all would be worse than none.
        withinLimits(codes).length < codes.length
          ? refusal("The page shows more recovery codes than Agentic Secret Management can save")
          : ask({ type: "recoveryCodes", ...about(origin), codes }),
    };
  };

  const start = async (task: Start): Promise<void> => {
    const ended = new AbortController();
    running.add(ended);
    const outcome = await runTask(task, appFor(task.taskId), ended.signal).catch(
      (error: unknown): Outcome => ({ status: "failed", message: String(error) }),
    );
    running.delete(ended);
    send({ type: "finished", taskId: task.taskId, outcome: brief(outcome) });
    reloadWhenIdle();
  };

  const reloadWhenIdle = (): void => {
    if (!reloadWanted) return;
    setTimeout(() => {
      if (running.size === 0) watcher.onReload();
    }, BEFORE_RELOAD_MS);
  };

  const greet = (message: AppToExtension): void => {
    if (message.type === "refused") return end(() => watcher.onRefused(message.reason));
    if (message.type !== "hello") return end(watcher.onLost);
    if (message.protocol !== PROTOCOL) return end(() => watcher.onRefused("version"));
    phase = "open";
    clearTimeout(greeting);
    watcher.onOpen();
  };

  const receive = (message: AppToExtension): void => {
    if (phase === "greeting") return greet(message);
    if (phase === "ended") return;
    if (message.type === "start") void start(message);
    if (message.type === "reload") {
      reloadWanted = true;
      reloadWhenIdle();
    }
    if (message.type === "secret") secrets.settle(message.requestId, message.answer);
    if (message.type === "verdict") verdicts.settle(message.requestId, message.verdict);
  };

  const greeting = setTimeout(() => end(watcher.onLost), HELLO_MS);
  port.onMessage.addListener(receive);
  port.onDisconnect.addListener(() => {
    // Unread, Chrome would report it as an error of the extension.
    void chrome.runtime.lastError;
    end(watcher.onLost);
  });
  port.postMessage({ type: "hello", protocol: PROTOCOL, version } satisfies ExtensionToApp);
};
