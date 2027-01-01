import { createHash } from "node:crypto";
import { cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium, type Page } from "playwright-core";
import { chromiumPath } from "./chromium.ts";
import { until } from "./until.ts";

const HOST = "ai.vectorlens.agenticsecretmanagement";
const built = join(import.meta.dirname, "../../build/extension");

/** Chrome derives the id from the public key in the manifest: the first 128 bits of its SHA-256, in letters a-p. */
export const extensionId = (): string => {
  const { key } = JSON.parse(readFileSync(join(built, "manifest.json"), "utf8")) as { key: string };
  const digest = createHash("sha256").update(Buffer.from(key, "base64")).digest("hex").slice(0, 32);
  return [...digest].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join("");
};

export const extensionVersion = (): string => (JSON.parse(readFileSync(join(built, "manifest.json"), "utf8")) as { version: string }).version;

/** The app's socket, in a folder of its own that also holds the browser's profile. */
export const newHome = () => {
  const home = mkdtempSync(join(tmpdir(), "agentic-secret-management-"));
  return { home, socket: join(home, "browser.sock"), remove: () => rmSync(home, { recursive: true, force: true, maxRetries: 5 }) };
};

/**
 * A copy of the extension that has only one language, so that Chromium uses it. On macOS the browser itself takes
 * its language from the settings of the whole system.
 */
export const onlyIn = (language: string, home: string): string => {
  const copy = join(home, "extension");
  cpSync(built, copy, { recursive: true });
  for (const other of readdirSync(join(copy, "_locales"))) {
    if (other !== language) rmSync(join(copy, "_locales", other), { recursive: true });
  }
  const manifest = JSON.parse(readFileSync(join(copy, "manifest.json"), "utf8")) as object;
  writeFileSync(join(copy, "manifest.json"), JSON.stringify({ ...manifest, default_locale: language }));
  return copy;
};

/** Chromium with a fresh profile, the built extension and a relay to the app's socket: a stand-in, unless given. */
export const startBrowser = async (home: string, socket: string, extension = built, relayCommand?: string[]) => {
  const relay = join(home, "relay");
  const command = relayCommand ?? [process.execPath, join(import.meta.dirname, "relay.ts"), socket];
  writeFileSync(relay, `#!/bin/sh\nexec ${command.map((part) => `'${part}'`).join(" ")}\n`, { mode: 0o700 });
  const profile = join(home, "profile");
  mkdirSync(join(profile, "NativeMessagingHosts"), { recursive: true });
  const host = { name: HOST, description: "Test", path: relay, type: "stdio", allowed_origins: [`chrome-extension://${extensionId()}/`] };
  writeFileSync(join(profile, "NativeMessagingHosts", `${HOST}.json`), JSON.stringify(host));

  const context = await chromium.launchPersistentContext(profile, {
    executablePath: chromiumPath(),
    headless: false,
    // Otherwise Playwright gives every page the same size, whatever size its window has.
    viewport: null,
    args: [
      "--headless=new",
      "--screen-info={1920x1080}",
      `--disable-extensions-except=${extension}`,
      `--load-extension=${extension}`,
    ],
  });

  /** Runs in the extension's service worker. */
  const inExtension = async <Result>(script: string): Promise<Result> =>
    (await until(() => context.serviceWorkers()[0], "the service worker")).evaluate(script) as Promise<Result>;

  return {
    context,
    title: () => inExtension<string>("chrome.action.getTitle({})"),
    /** Addresses of what Chrome still lists as downloaded. */
    downloads: () => inExtension<string[]>("chrome.downloads.search({}).then((items) => items.map(({ url }) => url))"),
    badge: () => inExtension<string>("chrome.action.getBadgeText({})"),
    alarm: () => inExtension<{ periodInMinutes: number } | null>('chrome.alarms.get("reconnect").then((alarm) => alarm ?? null)'),
    ringAlarm: () => inExtension<void>('chrome.alarms.create("reconnect", { when: Date.now(), periodInMinutes: 1 })'),
    window: (url: string): Promise<Page> => until(() => context.pages().find((page) => page.url() === url), `a window with ${url}`),
    hasWindow: (origin: string): boolean => context.pages().some((page) => page.url().startsWith(origin)),
    /** Without it Chromium turns an unpacked extension off as soon as that extension reloads. */
    allowUnpacked: async (): Promise<void> => {
      const page = await context.newPage();
      await page.goto("chrome://extensions");
      await page.evaluate("chrome.developerPrivate.updateProfileConfiguration({ inDeveloperMode: true })");
      await page.close();
    },
    close: () => context.close(),
  };
};

export type Browser = Awaited<ReturnType<typeof startBrowser>>;
