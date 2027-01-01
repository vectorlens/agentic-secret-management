import type { App } from "./app.ts";
import type { Outcome } from "./protocol.ts";
import { type Frame, openOwnWindow, type OwnWindow, PAGE_SIZE } from "./own-window.ts";

export const POLL_MS = 500;
/** How long something may take to show up before the person is asked to step in. */
export const PATIENCE_MS = 15_000;
export const USER_DEADLINE_MS = 10 * 60_000;

export type View =
  | { state: "closed" }
  | { state: "loading" }
  /** `outcome` holds as long as nothing has been done on the page yet, `reason` always. */
  | { state: "barred"; outcome: Outcome; reason: string }
  | { state: "ready"; main: Frame; frames: Frame[] };

/** A window in which only frames of the approved site are read or clicked. */
export const openGuidedWindow = async (url: string, mayClick: App["mayClick"], ended: AbortSignal) => {
  const window = await openOwnWindow(url, PAGE_SIZE, false, ended);
  const allowed = new Map<string, boolean>();

  const look = async (): Promise<View> => {
    if (!(await window.exists())) return { state: "closed" };
    if (!(await window.isLoaded())) return { state: "loading" };
    const frames = await window.frames();
    const [main] = frames;
    if (!main) return { state: "loading" };
    for (const { origin } of frames) {
      if (allowed.has(origin)) continue;
      const reply = await mayClick(origin);
      if (!reply.ok && reply.unknown) {
        return { state: "barred", outcome: { status: "failed", message: reply.message }, reason: reply.message };
      }
      allowed.set(origin, reply.ok);
    }
    if (!allowed.get(main.origin)) {
      const outcome: Outcome = { status: "site_mismatch", origin: main.origin };
      return { state: "barred", outcome, reason: "The page moved to another address" };
    }
    return { state: "ready", main, frames: frames.filter(({ origin }) => allowed.get(origin)) };
  };

  return { ...window, look };
};

export type Press = "pressed" | "settling" | "stuck" | "waiting" | "none_left";

/** Presses what is named one by one, each only when exactly one visible button or choice has that name. */
export const createPresser = (window: OwnWindow, labels: readonly string[], beforePress: (origin: string) => void = () => {}) => {
  const remaining = [...labels];
  let sightings = 0;
  let waitingSince = Date.now();

  return {
    waitAfresh: () => void (waitingSince = Date.now()),
    press: async (frames: Frame[]): Promise<Press> => {
      const [next] = remaining;
      if (next === undefined) return "none_left";
      const matching: { frame: Frame; result: string }[] = [];
      for (const frame of frames) {
        const result = await window.run(frame, (label) => globalThis.agenticSecrets!.canClick(label), next);
        if (result !== null && result !== "missing") matching.push({ frame, result });
      }
      const [only] = matching;
      if (matching.length !== 1 || only?.result !== "clicked") {
        sightings = 0;
        return matching.length > 0 || Date.now() - waitingSince > PATIENCE_MS ? "stuck" : "waiting";
      }
      // Two polls in a row, so the page has settled and everything already on it is known.
      if (++sightings < 2) return "settling";
      remaining.shift();
      sightings = 0;
      waitingSince = Date.now();
      beforePress(only.frame.origin);
      await window.run(only.frame, (label) => globalThis.agenticSecrets!.click(label), next);
      return "pressed";
    },
  };
};
