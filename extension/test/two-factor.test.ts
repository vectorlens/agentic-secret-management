import assert from "node:assert/strict";
import { describe, test } from "node:test";
import type { Consent } from "./fake-app.ts";
import { connectedBrowser, withSite } from "./harness.ts";
import { SETUP } from "./qr.ts";
import { MANUAL, OTP, PASSWORD, RECOVERY } from "./site.ts";
import { sleep, until } from "./until.ts";

const shared = connectedBrowser();

const enable = (url: string, extra: { clicks?: string[]; finishClicks?: string[] } = {}, consent: Partial<Consent> = {}) =>
  shared.app.run(
    { mode: "twoFactor", url, clicks: ["Włącz 2FA"], finishClicks: ["Zapisałem kody"], ...extra },
    { sites: [new URL(url).origin], secrets: { otp: OTP }, ...consent },
  );

describe("turning on two-factor sign-in", { concurrency: 6 }, () => {
  for (const [path, candidate] of [
    ["/2fa", SETUP],
    ["/2fa/picture", SETUP],
    ["/2fa/manual", MANUAL],
  ] as const) {
    test(`at ${path}: secret first, then the code, then the recovery codes`, withSite(async (site) => {
      const { outcome, saved, requests } = enable(`${site.origin}${path}`);
      assert.deepEqual(await outcome, { status: "two_factor_on", recovery_codes: "saved" });
      assert.deepEqual(saved, [{ twoFactor: [candidate] }, { recoveryCodes: RECOVERY }]);
      const order = requests.map(({ type }) => type).filter((type) => type !== "mayClick");
      assert.deepEqual(order, ["twoFactorSetup", "needSecret", "recoveryCodes"]);
      const paths = site.submissions.map(({ path }) => path);
      assert.deepEqual(paths, ["/2fa/confirm", "/2fa/done"], "the code also went to the form that turns 2FA off");
      assert.ok(!shared.browser.hasWindow(site.origin), "the window stayed open");
    }));
  }

  test("takes a list of orders for what it is, and saves the codes that come after", withSite(async (site) => {
    const { outcome, saved } = enable(`${site.origin}/2fa/orders`);
    assert.deepEqual(await outcome, { status: "two_factor_on", recovery_codes: "saved" });
    assert.deepEqual(saved, [{ twoFactor: [SETUP] }, { recoveryCodes: RECOVERY }]);
  }));

  for (const path of ["/2fa", "/2fa/orders"]) {
    test(`does not call it on when ${path} starts over after a wrong code`, withSite(async (site) => {
      const { outcome, saved } = enable(`${site.origin}${path}`, { finishClicks: [] }, { secrets: { otp: "000000" } });
      await until(() => site.submissions.length > 0, "the code");
      const window = await shared.browser.window(`${site.origin}/2fa`);
      await sleep(4_000);
      await window.close();
      assert.equal((await outcome).status, "two_factor_unfinished");
      assert.deepEqual(saved, [{ twoFactor: [SETUP] }]);
    }));
  }

  test("leaves the window open when the site shows no recovery codes", withSite(async (site) => {
    const { outcome } = enable(`${site.origin}/2fa/plain`, { finishClicks: [] });
    const window = await shared.browser.window(`${site.origin}/account`);
    await sleep(11_000);
    assert.ok(!window.isClosed());
    await window.close();
    assert.deepEqual(await outcome, { status: "two_factor_on", recovery_codes: "not_found" });
  }));

  test("saves the recovery codes once the person moves the page on, and waits for the last button", withSite(async (site) => {
    const { outcome, saved } = enable(`${site.origin}/2fa/guided`);
    const window = await shared.browser.window(`${site.origin}/2fa/accepted`);
    await sleep(10_000);
    await window.click("text=Kontynuuj");
    await until(() => saved.some((one) => "recoveryCodes" in one), "the recovery codes");
    await window.click("text=Pobierz");
    assert.deepEqual(await outcome, { status: "two_factor_on", recovery_codes: "saved" });
    assert.equal(site.submissions.at(-1)?.path, "/2fa/done");
  }));

  test("does it all without the person: password again, codes downloaded and the file deleted", withSite(async (site) => {
    const { outcome, saved } = enable(
      `${site.origin}/2fa/access`,
      { clicks: ["Włącz 2FA", "Kontynuuj"], finishClicks: ["Pobierz", "Zapisałem kody"] },
      { secrets: { otp: OTP, password: PASSWORD } },
    );
    assert.deepEqual(await outcome, { status: "two_factor_on", recovery_codes: "saved", codes_file: "removed" });
    assert.deepEqual(saved, [{ twoFactor: [SETUP] }, { recoveryCodes: RECOVERY }]);
    assert.deepEqual(site.submissions.map(({ path }) => path), ["/2fa/access", "/2fa/confirm", "/2fa/done"]);
    assert.ok(!(await shared.browser.downloads()).some((url) => url.startsWith(site.origin)));
  }));

  test("keeps the password from a form that asks for more than the password", withSite(async (site) => {
    const { outcome, requests } = enable(`${site.origin}/2fa/settings`, {}, { secrets: { otp: OTP, password: PASSWORD } });
    const window = await shared.browser.window(`${site.origin}/2fa/settings`);
    await sleep(4_000);
    assert.equal(await window.inputValue("[name=password]"), "");
    await window.close();
    assert.deepEqual(await outcome, { status: "cancelled" });
    assert.ok(!requests.some(({ type }) => type === "needSecret"));
  }));

  test("does not call it on while the last button is still waiting", withSite(async (site) => {
    const { outcome, saved } = enable(`${site.origin}/2fa/guided`, { clicks: ["Włącz 2FA", "Kontynuuj"] });
    const window = await shared.browser.window(`${site.origin}/2fa/accepted`);
    await until(() => saved.some((one) => "recoveryCodes" in one), "the recovery codes");
    await window.close();
    assert.equal((await outcome).status, "two_factor_unfinished");
  }));

  test("does not repeat a save of recovery codes that the person declined", withSite(async (site) => {
    const refusal = { ok: false, declined: true, message: "Declined" } as const;
    const { outcome, requests } = enable(`${site.origin}/2fa`, {}, { instead: ({ type }) => (type === "recoveryCodes" ? refusal : undefined) });
    const window = await shared.browser.window(`${site.origin}/2fa/codes`);
    const asked = () => requests.filter(({ type }) => type === "recoveryCodes").length;
    await until(asked, "the recovery codes");
    await sleep(3_000);
    assert.equal(asked(), 1);
    await window.close();
    assert.equal((await outcome).status, "two_factor_unfinished");
  }));

  test("saves nothing when it cannot read the QR code", withSite(async (site) => {
    const { outcome, saved } = enable(`${site.origin}/2fa/none`);
    const window = await shared.browser.window(`${site.origin}/2fa/none`);
    await sleep(4_000);
    assert.equal(await window.inputValue("[name=code]"), "");
    await window.close();
    assert.deepEqual(await outcome, { status: "cancelled" });
    assert.deepEqual(saved, []);
  }));

  test("tells the site nothing when the secret was not saved", withSite(async (site) => {
    const refusal = { ok: false, declined: false, message: "This login already has a code" } as const;
    const { outcome } = enable(`${site.origin}/2fa`, {}, { instead: ({ type }) => (type === "twoFactorSetup" ? refusal : undefined) });
    assert.deepEqual(await outcome, { status: "failed", message: refusal.message });
    assert.deepEqual(site.submissions, []);
    assert.ok(!shared.browser.hasWindow(site.origin));
  }));

  test("saves the recovery codes of an account that already has it on", withSite(async (site) => {
    const { outcome, saved } = shared.app.run(
      { mode: "recoveryCodes", url: `${site.origin}/2fa/codes`, clicks: [] },
      { sites: [site.origin] },
    );
    assert.deepEqual(await outcome, { status: "recovery_codes_saved", count: RECOVERY.length });
    assert.deepEqual(saved, [{ recoveryCodes: RECOVERY }]);
    assert.ok(!shared.browser.hasWindow(site.origin));
  }));

  test("does not save part of a list of recovery codes that is too long", withSite(async (site) => {
    const { outcome, saved } = shared.app.run(
      { mode: "recoveryCodes", url: `${site.origin}/2fa/many`, clicks: [] },
      { sites: [site.origin] },
    );
    assert.equal((await outcome).status, "not_saved");
    assert.deepEqual(saved, []);
    await (await shared.browser.window(`${site.origin}/2fa/many`)).close();
  }));
});
