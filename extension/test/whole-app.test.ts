import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { after, before, describe, test } from "node:test";
import { type Browser, startBrowser } from "./browser.ts";
import { API_KEY, OTP, PASSWORD, RECOVERY, type Site, startSite } from "./site.ts";
import { until } from "./until.ts";

// The extension, the relay, the app's core and the agent's tools together. Only 1Password and the person are made up.
const root = join(import.meta.dirname, "../..");
const program = (name: string): string => join(root, ".build/debug", name);

let folder: string, site: Site, app: ChildProcess, agent: ChildProcess, browser: Browser;
const answers = new Map<number, (result: Record<string, unknown>) => void>();

const call = async (tool: string, args: object): Promise<Record<string, string>> => {
  const id = answers.size + 1;
  const result = await new Promise<Record<string, any>>((resolve) => {
    answers.set(id, resolve);
    agent.stdin!.write(`${JSON.stringify({ jsonrpc: "2.0", id, method: "tools/call", params: { name: tool, arguments: args } })}\n`);
  });
  const text = result.content[0].text as string;
  return result.isError ? { error: text } : (JSON.parse(text) as Record<string, string>);
};

/** Asks until the task is over, as an agent would. */
const done = async (tool: string, args: object): Promise<Record<string, string>> => {
  let status = await call(tool, args);
  while (status.status === "in_progress" || status.status === "awaiting_approval") status = await call("wait", { task_id: status.task_id });
  return status;
};

const person = (answer: string): void => writeFileSync(join(folder, "site"), answer);
const saved = (): Record<string, string>[] =>
  existsSync(join(folder, "saved")) ? readFileSync(join(folder, "saved"), "utf8").trim().split("\n").map((line) => JSON.parse(line)) : [];

describe("the whole app", () => {
  before(async () => {
    // Short, since a socket's path may have at most 103 bytes.
    folder = mkdtempSync("/tmp/kcb");
    site = await startSite();
    writeFileSync(join(folder, "website"), site.origin);
    writeFileSync(join(folder, "agents"), String(process.pid));
    copyFileSync(join(root, "Tests/EndToEnd/fake-helper"), join(folder, "helper"));
    chmodSync(join(folder, "helper"), 0o700);
    app = spawn(program("TestApp"), [folder, program("CLI"), join(folder, "helper"), program("Relay")], { stdio: "inherit" });
    await until(() => existsSync(join(folder, "browser.sock")), "the app");
    const env = { ...process.env, CHAPERONE_TEST_FOLDER: folder };
    agent = spawn(program("CLI"), ["mcp"], { env, stdio: ["pipe", "pipe", "inherit"] });
    createInterface({ input: agent.stdout! }).on("line", (line) => {
      const { id, result } = JSON.parse(line);
      answers.get(id)?.(result);
    });
    browser = await startBrowser(folder, "", undefined, ["/usr/bin/env", `CHAPERONE_TEST_FOLDER=${folder}`, program("Relay")]);
    await until(async () => (await browser.badge()) === "", "the connection");
  });

  after(async () => {
    await browser?.close();
    agent?.kill();
    app?.kill();
    site?.server.close();
    site?.server.closeAllConnections();
    rmSync(folder, { recursive: true, force: true, maxRetries: 5 });
  });

  const page = (path: string) => ({ url: `${site.origin}${path}`, reason: "test" });

  test("signs in, and the agent never sees the password", async () => {
    person("s1");
    const status = await done("login", page("/login"));
    assert.equal(status.status, "submitted", JSON.stringify(status));
    assert.deepEqual(site.submissions.at(-1), { path: "/login", form: { email: "alice@example.com", password: PASSWORD } });
    assert.ok(!JSON.stringify(status).includes(PASSWORD));
  });

  test("makes an account whose password was saved first", async () => {
    person("suggested");
    const running = done("create_account", { ...page("/register"), title: "New shop", username: "new@example.com", company: "Example Ltd" });
    const window = await browser.window(`${site.origin}/register`);
    await until(() => window.inputValue("[name=repeat]").catch(() => ""), "the password");
    assert.deepEqual(saved().at(-1), { method: "createLogin", vault: "v2", title: "New shop", username: "new@example.com", website: site.origin });
    await window.check("[name=terms]");
    await window.click("text=Załóż konto");
    const status = await running;
    assert.equal(status.status, "submitted", JSON.stringify(status));
    assert.equal((await call("confirm_account", { task_id: status.task_id })).status, "account_confirmed");
    assert.equal(saved().at(-1)?.method, "confirmLogin");
  });

  test("saves a new key without showing it to the agent", async () => {
    person("suggested");
    const status = await done("save_secret", { ...page("/keys"), clicks: ["Create Token"], item: "Shop", field: "API key" });
    assert.equal(status.status, "saved", JSON.stringify(status));
    assert.equal(saved().at(-1)?.value, API_KEY);
    assert.ok(!JSON.stringify(status).includes(API_KEY));
  });

  test("turns on two-factor codes", async () => {
    person("s1");
    const status = await done("enable_two_factor", { ...page("/2fa"), clicks: ["Włącz 2FA"], account: "Shop" });
    assert.equal(status.status, "two_factor_on", JSON.stringify(status));
    assert.deepEqual(saved().slice(-3).map(({ method }) => method), ["addCode", "storeSecret", "confirmCode"]);
    assert.equal(saved().at(-2)?.value, RECOVERY.join(", "));
    assert.ok(site.submissions.some(({ form }) => form.code === OTP));
  });

  test("does nothing after a refusal", async () => {
    person("no");
    const before = site.submissions.length;
    assert.equal((await done("login", page("/login"))).status, "denied");
    assert.equal(site.submissions.length, before);
  });
});
