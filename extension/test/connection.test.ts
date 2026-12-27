import assert from "node:assert/strict";
import { describe, test } from "node:test";
import type { AppToExtension } from "../src/protocol.ts";
import { type Browser, extensionVersion, newHome, onlyIn, startBrowser } from "./browser.ts";
import { type FakeApp, HELLO, startFakeApp, type Task } from "./fake-app.ts";
import { withSite } from "./harness.ts";
import { API_KEY, PASSWORD, type Site } from "./site.ts";
import { sleep, until } from "./until.ts";

type Setting = { site: Site; app: FakeApp; browser: Browser };

const withApp = (greeting: ((site: Site, time: number) => AppToExtension[]) | undefined, use: (setting: Setting) => Promise<void>) =>
  withSite(async (site) => {
    const { home, socket, remove } = newHome();
    const app = await startFakeApp(socket, greeting && ((time) => greeting(site, time)));
    let browser: Browser | undefined;
    try {
      browser = await startBrowser(home, socket);
      await app.connected();
      await use({ site, app, browser });
    } finally {
      await browser?.close();
      await app.quit();
      remove();
    }
  });

const login = (site: Site, path: string) => ({ mode: "login", url: `${site.origin}${path}` }) satisfies Task;
const key = (site: Site, path = "/keys") =>
  ({ mode: "save", url: `${site.origin}${path}`, clicks: ["Create Token"], prefix: "demo|" }) satisfies Task;

describe("the connection to the app", { concurrency: true }, () => {
  test("says hello first and does nothing for an app that skips it", withApp(
    (site) => [
      { type: "start", taskId: "too-early", ...login(site, "/login") },
      HELLO,
    ],
    async ({ site, app, browser }) => {
      const [connection] = app.connections;
      await until(() => connection!.socket.destroyed, "the extension to hang up");
      await sleep(2_000);
      assert.deepEqual(connection!.received, [{ type: "hello", protocol: 1, version: extensionVersion() }]);
      assert.ok(!browser.hasWindow(site.origin));
      assert.equal(await browser.badge(), "!");
    },
  ));

  for (const [reason, title] of [
    ["version", "Agentic Secret Management is not working. The app and this extension are different versions, so update both."],
    ["busy", "Agentic Secret Management is not working here. It is connected to another browser profile."],
  ] as const) {
    test(`says why the app refused it (${reason}) and tries again`, withApp(
      (_, time) => [time === 1 ? { type: "refused", reason } : HELLO],
      async ({ app, browser }) => {
        await until(async () => (await browser.title()) === title, "the reason");
        assert.equal(await browser.badge(), "!");
        await until(() => app.connections[0]!.socket.destroyed, "the extension to hang up");
        assert.equal((await browser.alarm())?.periodInMinutes, 1);
        await browser.ringAlarm();
        await until(async () => (await browser.title()) === "Agentic Secret Management is working", "the next attempt");
      },
    ));
  }

  test("reloads itself when the app asks, but only once no task is running", withApp(undefined, async ({ site, app, browser }) => {
    await browser.allowUnpacked();
    const { outcome } = app.run(login(site, "/get-form"), { sites: [site.origin], secrets: { username: "alice" } });
    const window = await browser.window(`${site.origin}/get-form`);
    app.send({ type: "reload" });
    await sleep(3_000);
    assert.equal(app.connections.length, 1);
    assert.ok(!app.connections[0]!.socket.destroyed);
    await window.close();
    assert.deepEqual(await outcome, { status: "cancelled" });
    await app.connected(2);
  }));

  test("hangs up on an app that never says hello", withApp(
    () => [],
    async ({ app }) => {
      await until(() => app.connections[0]!.socket.destroyed, "the extension to hang up", 25_000);
    },
  ));

  test("gives up on a request that gets no answer, and ignores a late one", withApp(undefined, async ({ site, app, browser }) => {
    const sites = [site.origin];
    const giveUp = async (run: ReturnType<FakeApp["run"]>, afterMs: number): Promise<void> => {
      // From the question on: opening the page first takes as long as the machine needs.
      await until(() => run.requests.length > 0, "the extension to ask", 60_000);
      const askedAt = Date.now();
      assert.deepEqual(await run.outcome, { status: "failed", message: "Agentic Secret Management did not answer in time" });
      const took = Date.now() - askedAt;
      assert.ok(took >= afterMs - 2_000 && took < afterMs + 8_000, `gave up after ${took} ms`);
      const asked = run.requests.length;
      run.answer(run.requests[0]!);
      await sleep(1_000);
      assert.equal(run.requests.length, asked);
    };
    await Promise.all([
      giveUp(app.run(key(site), { sites, instead: () => null }), 20_000),
      giveUp(app.run(login(site, "/login"), { sites, secrets: { username: "alice" }, instead: () => null }), 45_000),
    ]);
    assert.ok(!browser.hasWindow(site.origin));
    assert.deepEqual(site.submissions, []);
  }));

  test("clears and closes its windows when the app goes away, and starts afresh with the next one", withApp(
    undefined,
    async ({ site, app, browser }) => {
      const sites = [site.origin];
      const secrets = { username: "alice@example.com", password: PASSWORD };
      app.run(login(site, "/get-form"), { sites, secrets });
      app.run(key(site, "/keys/twins"), { sites });
      const form = await browser.window(`${site.origin}/get-form`);
      const twins = await browser.window(`${site.origin}/keys/twins`);
      await until(async () => (await form.inputValue("[name=password]")) === PASSWORD, "the typed password");
      const typed: string[] = [];
      await form.exposeFunction("report", (value: string) => typed.push(value));
      await form.evaluate('document.querySelector("[name=password]").addEventListener("input", (event) => report(event.target.value))');

      app.disconnect();
      await until(() => form.isClosed() && twins.isClosed(), "the windows to close");
      assert.deepEqual(typed, [""]);

      await browser.ringAlarm();
      await app.connected(2);
      assert.equal((await app.run(login(site, "/login"), { sites, secrets }).outcome).status, "submitted");
      assert.equal(app.connections[1]!.received.filter(({ type }) => type === "finished").length, 1);
    },
  ));

  test("keeps the windows that show or took something only once when the app goes away", withApp(
    undefined,
    async ({ site, app, browser }) => {
      const sites = [site.origin];
      const savingKey = app.run(key(site), { sites, instead: ({ type }) => (type === "captured" ? null : undefined) });
      const secrets = { username: "alice@example.com", password: PASSWORD };
      app.run({ mode: "signup", url: `${site.origin}/register`, profile: { username: secrets.username } }, { sites, secrets });
      const enabling = app.run(
        { mode: "twoFactor", url: `${site.origin}/2fa`, clicks: ["Włącz 2FA"], finishClicks: [] },
        { sites, instead: ({ type }) => (type === "needSecret" ? null : undefined) },
      );
      const register = await browser.window(`${site.origin}/register`);
      const password = () => register.inputValue("[name=repeat]");
      await until(async () => (await password()) === PASSWORD, "the filled form");
      await until(() => savingKey.requests.some(({ type }) => type === "captured"), "the new key");
      await until(() => enabling.saved.length === 1, "the two-factor secret");

      app.disconnect();
      await sleep(2_500);
      assert.equal(await password(), PASSWORD);
      assert.equal(await (await browser.window(`${site.origin}/keys`)).textContent("#out"), API_KEY);
      await browser.window(`${site.origin}/2fa`);
    },
  ));

  for (const [language, notRunning, connected] of [
    ["en", "Agentic Secret Management is not running on this Mac. Open the app, then click here.", "Agentic Secret Management is working"],
    ["pl", "Agentic Secret Management nie jest uruchomiony na tym Macu. Otwórz aplikację, a potem kliknij tutaj.", "Agentic Secret Management działa"],
  ] as const) {
    test(`says in each language (${language}) whether the app is running, and tries every minute`, async () => {
      const { home, socket, remove } = newHome();
      const browser = await startBrowser(home, socket, onlyIn(language, home));
      try {
        await until(async () => (await browser.title()) === notRunning, "the title without the app");
        assert.equal(await browser.badge(), "!");
        assert.equal((await browser.alarm())?.periodInMinutes, 1);
        const app = await startFakeApp(socket);
        await browser.ringAlarm();
        await until(async () => (await browser.title()) === connected, "the title with the app");
        assert.equal(await browser.badge(), "");
        await app.quit();
        await until(async () => (await browser.title()) === notRunning, "the title after the app quit");
      } finally {
        await browser.close();
        remove();
      }
    });
  }
});
