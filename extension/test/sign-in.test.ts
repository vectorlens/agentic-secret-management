import assert from "node:assert/strict";
import { describe, test } from "node:test";
import type { Consent } from "./fake-app.ts";
import { connectedBrowser, secondName, withSite } from "./harness.ts";
import { OTP, PASSWORD } from "./site.ts";
import { sleep, until } from "./until.ts";

const USERNAME = "alice@example.com";
const shared = connectedBrowser();

const signIn = (url: string, secrets: Consent["secrets"] = {}, extra: Partial<Consent> = {}) =>
  shared.app.run(
    { mode: "login", url },
    { sites: [new URL(url).origin], secrets: { username: USERNAME, password: PASSWORD, ...secrets }, ...extra },
  );

/** The task must still be open while the site waits for the person. */
const staysOpen = async (outcome: Promise<unknown>): Promise<void> =>
  assert.equal(await Promise.race([outcome, sleep(5_000).then(() => "open")]), "open");

describe("signing in", { concurrency: 5 }, () => {
  test("signs in with one form and leaves the session to the agent's own tab", withSite(async (site) => {
    const outcome = await signIn(`${site.origin}/login`).outcome;
    assert.deepEqual(outcome, { status: "submitted", page: `${new URL(site.origin).host}/account` });
    assert.deepEqual(site.submissions, [{ path: "/login", form: { email: USERNAME, password: PASSWORD } }]);
    const cookies = await shared.browser.context.cookies(site.origin);
    assert.ok(cookies.some((cookie) => cookie.name === site.sessionCookie));
    assert.ok(!shared.browser.hasWindow(site.origin), "the window stayed open");
  }));

  test("walks through username, password and a six-box one-time code", withSite(async (site) => {
    const outcome = await signIn(`${site.origin}/two-step`, { otp: OTP }).outcome;
    assert.equal(outcome.status, "submitted");
    assert.deepEqual(site.submissions.at(-1), { path: "/two-step/done", form: { digit: OTP } });
  }));

  test("reports the address and types nothing when the site redirects elsewhere", withSite(async (site) => {
    const outcome = await signIn(`${secondName(site)}/moved`).outcome;
    assert.deepEqual(outcome, { status: "site_mismatch", origin: site.origin });
    assert.deepEqual(site.submissions, []);
  }));

  for (const [path, status] of [
    ["/change-password", "failed"],
    ["/foreign-form", "site_mismatch"],
    ["/foreign-button", "site_mismatch"],
  ] as const) {
    test(`does not type the password into ${path}`, withSite(async (site) => {
      assert.equal((await signIn(`${site.origin}${path}`).outcome).status, status);
      assert.deepEqual(site.submissions, []);
    }));
  }

  for (const path of ["/get-form", "/confirm-code"]) {
    test(`leaves ${path} to the person instead of sending a secret`, withSite(async (site) => {
      const { outcome } = signIn(`${site.origin}${path}`, { otp: OTP });
      const window = await shared.browser.window(`${site.origin}${path}`);
      await sleep(2_500);
      assert.equal(window.url(), `${site.origin}${path}`);
      assert.deepEqual(site.submissions, []);
      if (path === "/confirm-code") assert.equal(await window.inputValue("[name=digit]"), "");
      else assert.equal(await window.inputValue("[name=password]"), PASSWORD);
      await window.close();
      assert.deepEqual(await outcome, { status: "cancelled" });
    }));
  }

  test("stops after the site refuses the password", withSite(async (site) => {
    const outcome = await signIn(`${site.origin}/login`, { password: "outdated-password" }).outcome;
    assert.deepEqual(outcome, { status: "rejected" });
    assert.equal(site.submissions.length, 1);
  }));

  test("ends the task and closes the window when the app cannot read the secret", withSite(async (site) => {
    const answer = { status: "failed", message: "1Password is locked" } as const;
    const outcome = await signIn(`${site.origin}/login`, {}, { instead: () => answer }).outcome;
    assert.deepEqual(outcome, answer);
    assert.ok(!shared.browser.hasWindow(site.origin));
  }));

  test("leaves the window to the person when the app fails after something was typed", withSite(async (site) => {
    const instead: Consent["instead"] = (request) =>
      request.type === "needSecret" && request.kind === "password" ? { status: "failed", message: "Locked" } : undefined;
    const { outcome } = signIn(`${site.origin}/two-step`, {}, { instead });
    const window = await shared.browser.window(`${site.origin}/two-step/password`);
    await sleep(2_000);
    assert.equal(await window.inputValue("[name=password]"), "");
    await window.close();
    assert.deepEqual(await outcome, { status: "cancelled" });
  }));

  test("does not call a sign-in done while the site waits for a check", withSite(async (site) => {
    const { outcome } = signIn(`${site.origin}/login-checked`);
    const window = await shared.browser.window(`${site.origin}/check`);
    await staysOpen(outcome);
    await window.click("text=Już kliknięte");
    assert.deepEqual(await outcome, { status: "submitted", page: `${new URL(site.origin).host}/account` });
  }));
});

describe("signing up", { concurrency: 5 }, () => {
  const signUp = (url: string, profile: { username: string; company?: string }) =>
    shared.app.run(
      { mode: "signup", url, profile },
      { sites: [new URL(url).origin], secrets: { username: profile.username, password: PASSWORD } },
    );

  test("fills the form and leaves the terms and the button to the person", withSite(async (site) => {
    const { outcome } = signUp(`${site.origin}/register`, { username: USERNAME, company: "Example Ltd" });
    const form = await shared.browser.window(`${site.origin}/register`);
    await until(async () => (await form.inputValue("[name=repeat]")) !== "", "the filled form");
    assert.equal(await form.isChecked("[name=terms]"), false);
    assert.deepEqual(site.submissions, []);
    await form.check("[name=terms]");
    await form.click("text=Załóż konto");
    assert.deepEqual(await outcome, { status: "submitted", page: `${new URL(site.origin).host}/account` });
    const sent = { company: "Example Ltd", email: USERNAME, password: PASSWORD, repeat: PASSWORD, terms: "yes" };
    assert.deepEqual(site.submissions, [{ path: "/register", form: sent }]);
  }));

  test("does not call a registration done before the code from the email", withSite(async (site) => {
    const { outcome } = signUp(`${site.origin}/register-checked`, { username: USERNAME });
    const form = await shared.browser.window(`${site.origin}/register-checked`);
    await until(async () => (await form.inputValue("[name=password]")) !== "", "the filled form");
    await form.click("text=Załóż konto");
    const window = await shared.browser.window(`${site.origin}/mail-code`);
    await staysOpen(outcome);
    await window.fill("[name=code]", "123");
    await window.click("text=Dalej");
    assert.deepEqual(await outcome, { status: "submitted", page: `${new URL(site.origin).host}/account` });
  }));
});
