import type { App } from "./app.ts";
import type { Outcome } from "./protocol.ts";
import { createPresser, openGuidedWindow, PATIENCE_MS, POLL_MS, USER_DEADLINE_MS } from "./guided-window.ts";
import { type Frame, type OwnWindow, sleep } from "./own-window.ts";

const STORE_ATTEMPTS = 3;
const STORE_RETRY_MS = 5_000;

type Found = { frame: Frame; values: string[] };

/**
 * Presses the buttons and stores the value that appeared afterwards. Once anything has been pressed the window
 * closes only after a successful save, because many sites show a key just once.
 */
export const saveKey = async (
  url: string,
  clicks: string[],
  prefix: string | null,
  app: Pick<App, "mayClick" | "storeKey">,
  ended: AbortSignal,
): Promise<Outcome> => {
  const window = await openGuidedWindow(url, app.mayClick, ended);
  const presser = createPresser(window, clicks, window.keep);
  const deadline = Date.now() + USER_DEADLINE_MS;
  /** Everything readable before the first press; the key is what is new since then. */
  const known = new Set<string>();
  const seenAtHandover = new Set<string>();
  let pressed = false;
  let handedToUser = false;
  let progressAt = Date.now();
  let previous = "";
  /** Without a prefix the first thing to show up may be the key's ID, so the person decides and may say "not this one". */
  const asks = (): boolean => handedToUser || prefix === null;

  const close = async (outcome: Outcome): Promise<Outcome> => {
    await window.close();
    return outcome;
  };
  const leaveOpen = async (message: string): Promise<Outcome> => {
    await window.focus();
    return { status: "not_saved", message };
  };
  const handOver = async (): Promise<void> => {
    if (handedToUser) return;
    handedToUser = true;
    for (const { documentId } of await window.frames()) seenAtHandover.add(documentId);
    await window.focus();
  };

  while (Date.now() < deadline) {
    await sleep(POLL_MS);
    const view = await window.look();
    if (view.state === "loading") continue;
    if (view.state === "closed") {
      return pressed ? { status: "not_saved", message: "The window was closed before the key was saved" } : { status: "cancelled" };
    }
    if (view.state === "barred") return pressed ? leaveOpen(view.reason) : close(view.outcome);
    const { frames, main } = view;

    if (!pressed) {
      // A click that loads another page takes its own trace with it, so a new document counts as one too.
      pressed =
        handedToUser &&
        (!seenAtHandover.has(main.documentId) ||
          (await any(window, frames, () => globalThis.agenticSecrets!.personClicked())));
      if (pressed) window.keep();
      else {
        for (const frame of frames) {
          const texts = await window.run(frame, (start) => globalThis.agenticSecrets!.keyTexts(start), prefix);
          texts?.shown.forEach((text) => known.add(text));
        }
      }
    }

    if (!handedToUser) {
      const press = await presser.press(frames);
      if (press === "pressed") {
        pressed = true;
        progressAt = Date.now();
      }
      if (press === "stuck") await handOver();
      if (press !== "none_left") continue;
    }
    if (!pressed) continue;

    const found = await newKey(window, frames, prefix, known);
    const current = found?.values.join("\n") ?? "";
    if (!found || current !== previous) {
      previous = current;
      if (Date.now() - progressAt > PATIENCE_MS) await handOver();
      continue;
    }
    for (let attempt = 1; ; attempt++) {
      const verdict = await app.storeKey(found.frame.origin, found.values, asks());
      if (verdict.ok) return close({ status: "submitted", page: await window.place() });
      if (verdict.declined && asks()) {
        await handOver();
        found.values.forEach((value) => known.add(value));
        break;
      }
      if (verdict.declined || verdict.unknown || attempt === STORE_ATTEMPTS) return leaveOpen(verdict.message);
      await sleep(STORE_RETRY_MS);
    }
  }
  return pressed ? leaveOpen("No key appeared on the page") : close({ status: "timed_out" });
};

const any = async (window: OwnWindow, frames: Frame[], test: () => boolean): Promise<boolean> =>
  (await Promise.all(frames.map((frame) => window.run(frame, test)))).includes(true);

const newKey = async (
  window: OwnWindow,
  frames: Frame[],
  prefix: string | null,
  known: ReadonlySet<string>,
): Promise<Found | null> => {
  for (const frame of frames) {
    const texts = await window.run(frame, (start) => globalThis.agenticSecrets!.keyTexts(start), prefix);
    const values = [...new Set([...(texts?.shown ?? []), ...(texts?.hidden ?? [])])].filter((text) => !known.has(text));
    if (values.length > 0) return { frame, values };
  }
  return null;
};
