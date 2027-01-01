import assert from "node:assert/strict";
import { describe, test } from "node:test";
import type { Consent } from "./fake-app.ts";
import { connectedBrowser, secondName, withSite } from "./harness.ts";
import { API_KEY, MANY_KEYS, OLD_KEY } from "./site.ts";
import { sleep, until } from "./until.ts";

const shared = connectedBrowser();

const save = (url: string, extra: { clicks?: string[]; prefix?: string | null } = {}, consent: Partial<Consent> = {}) =>
  shared.app.run(
    { mode: "save", url, clicks: ["Create Token"], prefix: "demo|", ...extra },
    { sites: [new URL(url).origin], ...consent },
  );

describe("saving a key", { concurrency: 5 }, () => {
  test("presses the button and saves the new key, not the one already on the page", withSite(async (site) => {
    const { outcome, saved } = save(`${site.origin}/keys`);
    assert.equal((await outcome).status, "submitted");
    assert.deepEqual(saved, [{ key: API_KEY, asked: false }]);
    assert.ok(!shared.browser.hasWindow(site.origin), "the window with the key stayed open");
  }));

  test("follows a second button and reads a masked field", withSite(async (site) => {
    const { outcome, saved } = save(`${site.origin}/keys/confirm`, { clicks: ["Generate", "Confirm"] });
    assert.equal((await outcome).status, "submitted");
    assert.deepEqual(saved, [{ key: API_KEY, asked: false }]);
  }));

  test("offers both when it does not know the prefix and finds two", withSite(async (site) => {
    const { outcome, requests } = save(`${site.origin}/keys/pair`, { prefix: null });
    assert.equal((await outcome).status, "submitted");
    const [captured] = requests.filter((request) => request.type === "captured");
    assert.deepEqual(captured?.values, [API_KEY, "client-id-9876543210abc"]);
  }));

  test("without a prefix the person can say that it is not the key, and gets to the right one", withSite(async (site) => {
    const { outcome, saved, requests } = save(`${site.origin}/keys/id-first`, { prefix: null }, {
      instead: (request) => (request.type === "captured" && !request.values.includes(API_KEY) ? { ok: false, declined: true, message: "Not this" } : undefined),
    });
    await until(() => requests.some(({ type }) => type === "captured"), "the first question");
    const window = await shared.browser.window(`${site.origin}/keys/id-first`);
    await window.click("text=Pokaż");
    assert.equal((await outcome).status, "submitted");
    assert.deepEqual(saved, [{ key: API_KEY, asked: true }]);
  }));

  test("sends at most twenty values and none that is too long", withSite(async (site) => {
    const { outcome, requests } = save(`${site.origin}/keys/many`);
    assert.equal((await outcome).status, "submitted");
    const [captured] = requests.filter((request) => request.type === "captured");
    assert.deepEqual(captured?.values, MANY_KEYS.slice(0, 20));
  }));

  test("lets the person press a button it cannot find, even when that loads another page", withSite(async (site) => {
    const { outcome, saved, requests } = save(`${site.origin}/keys/renamed`);
    const window = await shared.browser.window(`${site.origin}/keys/renamed`);
    await sleep(17_000);
    assert.deepEqual(saved, []);
    await window.click("text=Utwórz klucz");
    assert.equal((await outcome).status, "submitted");
    assert.deepEqual(saved, [{ key: API_KEY, asked: true }]);
    assert.ok(!JSON.stringify(requests).includes(OLD_KEY));
  }));

  for (const [what, page, clicks] of [
    ["buttons that a narrow window would hide", "wide", ["New key", "Create Token"]],
    ["an entry of a list that the page draws itself", "list", ["30 days", "Never", "Create Token"]],
    ["a radio button, an entry of a real list and one of a menu", "choices", ["Somewhere else", "Never", "More", "Create Token"]],
    ["the button in a dialog, not the one of the same name behind it", "dialog", ["Create Token", "Create Token"]],
  ] as const) test(`presses ${what}`, withSite(async (site) => {
    const { outcome, saved } = save(`${site.origin}/keys/${page}`, { clicks: [...clicks] });
    assert.equal((await outcome).status, "submitted");
    assert.deepEqual(saved, [{ key: API_KEY, asked: false }]);
  }));

  test("presses neither of two buttons with the same name", withSite(async (site) => {
    const { outcome } = save(`${site.origin}/keys/twins`);
    const window = await shared.browser.window(`${site.origin}/keys/twins`);
    await sleep(3_000);
    assert.equal(await window.evaluate("window.clicks ?? 0"), 0);
    await window.close();
    assert.deepEqual(await outcome, { status: "cancelled" });
  }));

  test("does not save a key the page shows shortened", withSite(async (site) => {
    const { outcome, saved } = save(`${site.origin}/keys/short`);
    const window = await shared.browser.window(`${site.origin}/keys/short`);
    await until(async () => (await window.textContent("#out"))?.includes("…"), "the shortened key");
    await sleep(2_500);
    assert.deepEqual(saved, []);
    await window.close();
    assert.equal((await outcome).status, "not_saved");
  }));

  test("tries a failed save again, then keeps the window with the key open, and presses only once", withSite(async (site) => {
    const refusal = { ok: false, declined: false, message: "1Password did not save it" } as const;
    const { outcome, requests } = save(`${site.origin}/keys`, {}, { instead: ({ type }) => (type === "captured" ? refusal : undefined) });
    assert.deepEqual(await outcome, { status: "not_saved", message: refusal.message });
    assert.equal(requests.filter(({ type }) => type === "captured").length, 3);
    const window = await shared.browser.window(`${site.origin}/keys`);
    assert.equal(await window.textContent("#out"), API_KEY);
    assert.equal(await window.evaluate("window.clicks"), 1);
    await window.close();
  }));

  for (const [what, refusal] of [
    ["the person said no", { ok: false, declined: true, message: "Declined" }],
    ["a save with an unknown result", { ok: false, declined: false, unknown: true, message: "Not known" }],
  ] as const) test(`does not ask again after ${what}`, withSite(async (site) => {
    const { outcome, requests } = save(`${site.origin}/keys`, {}, { instead: ({ type }) => (type === "captured" ? refusal : undefined) });
    assert.deepEqual(await outcome, { status: "not_saved", message: refusal.message });
    assert.equal(requests.filter(({ type }) => type === "captured").length, 1);
    await (await shared.browser.window(`${site.origin}/keys`)).close();
  }));

  test("presses and reads nothing on a site the person did not approve", withSite(async (site) => {
    const { outcome, requests } = save(`${secondName(site)}/keys`, {}, { sites: [site.origin] });
    assert.deepEqual(await outcome, { status: "site_mismatch", origin: secondName(site) });
    assert.deepEqual(requests.map(({ type }) => type), ["mayClick"]);
  }));
});
