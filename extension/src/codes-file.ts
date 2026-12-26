import type { CodesFile } from "./protocol.ts";

const ARMED_MS = 10_000;
const FINISH_WAIT_MS = 5_000;

const isFrom = ({ finalUrl, url, referrer }: chrome.downloads.DownloadItem, origin: string): boolean =>
  [finalUrl, url, referrer].some((address) => URL.parse(address)?.origin === origin);

const discard = async (id: number): Promise<CodesFile> => {
  await chrome.downloads.cancel(id).catch(() => undefined);
  const deadline = Date.now() + FINISH_WAIT_MS;
  while (Date.now() < deadline) {
    const [item] = await chrome.downloads.search({ id });
    if (!item) return "removed";
    if (item.state !== "in_progress") {
      if (item.state === "complete" && item.exists) {
        const gone = await chrome.downloads.removeFile(id).then(() => true, () => false);
        if (!gone) return "left";
      }
      await chrome.downloads.erase({ id });
      return "removed";
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return "left";
};

/**
 * Some sites turn two-factor sign-in on only after the codes have been downloaded. They are in 1Password
 * by then, so the plain-text copy goes. Only the first download from the site right after Agentic Secret Management's own
 * press counts, so files that the person downloads stay.
 */
export const watchCodesFile = () => {
  let armed: { origin: string; until: number } | null = null;
  let discarding: Promise<CodesFile> | null = null;

  const onCreated = (item: chrome.downloads.DownloadItem): void => {
    if (!armed || Date.now() > armed.until || !isFrom(item, armed.origin)) return;
    armed = null;
    discarding = discard(item.id).catch((): CodesFile => "left");
  };

  return {
    arm: (origin: string): void => {
      armed = { origin, until: Date.now() + ARMED_MS };
      if (!chrome.downloads.onCreated.hasListener(onCreated)) chrome.downloads.onCreated.addListener(onCreated);
    },
    /** Null when nothing was downloaded. */
    stop: async (): Promise<CodesFile | null> => {
      chrome.downloads.onCreated.removeListener(onCreated);
      return discarding;
    },
  };
};
