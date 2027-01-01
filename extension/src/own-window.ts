import type {} from "./page-api.ts";

export type Frame = { frameId: number; documentId: string; origin: string };

/** Enough for a sign-in form. */
export const FORM_SIZE = { width: 520, height: 760 };
/** Like the tab where the names of the buttons were read: in a narrow window many sites hide or shorten them. */
export const PAGE_SIZE = { width: 1280, height: 860 };

/**
 * A popup window of its own. It never joins an agent's tab group, so browser agents, which only
 * reach the tabs in their group, cannot read it while it holds a password. When `ended` fires it closes,
 * unless `keep` was called.
 */
export const openOwnWindow = async (url: string, size: typeof FORM_SIZE, focused: boolean, ended: AbortSignal) => {
  const window = await chrome.windows.create({ url, type: "popup", ...size, focused });
  const windowId = window?.id;
  const tabId = window?.tabs?.[0]?.id;
  if (windowId === undefined || tabId === undefined) throw new Error("Chrome did not open a window");

  const frames = async (): Promise<Frame[]> => {
    const all = (await chrome.webNavigation.getAllFrames({ tabId })) ?? [];
    return all
      .filter((frame) => /^https?:/.test(frame.url) && !frame.errorOccurred)
      .sort((a, b) => a.frameId - b.frameId)
      .map((frame) => ({ frameId: frame.frameId, documentId: frame.documentId, origin: new URL(frame.url).origin }));
  };

  /** Pinned to one document: if the page navigates in between, the call fails instead of reaching the next page. */
  const inject = async <Args extends unknown[], Result>(
    frame: Frame,
    func: (...args: Args) => Result,
    ...args: Args
  ): Promise<Awaited<Result> | null> => {
    const target = { tabId, documentIds: [frame.documentId] };
    try {
      await chrome.scripting.executeScript({ target, files: ["src/page.js"] });
      // Sandboxed user content keeps the site's address but not its origin.
      const [origin] = await chrome.scripting.executeScript({ target, func: () => self.origin });
      if (origin?.result !== frame.origin) return null;
      const [injection] = await chrome.scripting.executeScript({ target, func, args });
      return injection?.result ?? null;
    } catch {
      return null;
    }
  };

  let kept = false;
  const focus = () => chrome.windows.update(windowId, { focused: true }).catch(() => undefined);
  const close = async (): Promise<void> => {
    if (ended.aborted && kept) return;
    for (const frame of await frames().catch(() => [])) await inject(frame, () => globalThis.agenticSecrets!.clearSecrets());
    await chrome.windows.remove(windowId).catch(() => undefined);
  };
  ended.addEventListener("abort", () => void (kept ? focus() : close()), { once: true });
  if (ended.aborted) await close();

  const run = async <Args extends unknown[], Result>(
    frame: Frame,
    func: (...args: Args) => Result,
    ...args: Args
  ): Promise<Awaited<Result> | null> => (ended.aborted ? null : inject(frame, func, ...args));

  /** Without the query, which may carry tokens. */
  const place = async (): Promise<string> => {
    const frame = await chrome.webNavigation.getFrame({ tabId, frameId: 0 }).catch(() => null);
    const url = URL.parse(frame?.url ?? "");
    return url ? `${url.host}${url.pathname}`.slice(0, 200) : "";
  };

  return {
    place,
    frames,
    run,
    exists: async () => !ended.aborted && (await chrome.tabs.get(tabId).then(() => true, () => false)),
    isLoaded: () => chrome.tabs.get(tabId).then((tab) => tab.status === "complete", () => false),
    focus,
    /** From here on, closing the window with the connection would lose something the site shows or accepts only once. */
    keep: () => void (kept = true),
    close,
  };
};

export type OwnWindow = Awaited<ReturnType<typeof openOwnWindow>>;

export const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));
