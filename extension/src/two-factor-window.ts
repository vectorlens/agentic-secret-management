import type { App, AskSecret } from "./app.ts";
import { watchCodesFile } from "./codes-file.ts";
import type { Outcome } from "./protocol.ts";
import { createPresser, openGuidedWindow, PATIENCE_MS, POLL_MS, USER_DEADLINE_MS } from "./guided-window.ts";
import { type Frame, type OwnWindow, sleep } from "./own-window.ts";

/** Polls without a code field before the site counts as having accepted the code. */
const SETTLED_POLLS = 4;
const RECOVERY_CODES_WAIT_MS = 8_000;
const MAX_STORE_ATTEMPTS = 3;
/** The last button is often what turns it on, so its request must not be cut off by closing the window. */
const AFTER_LAST_BUTTON_MS = 3_000;
const CODE_PERIOD_S = 30;
/** Seconds into the period after which a code could expire on its way to the site. */
const LATE_IN_PERIOD_S = 22;

/**
 * Sites ask for the password again before they show the set-up. Given at most once, and never on a page
 * with anything else to fill in, because a password can also confirm turning the protection off.
 */
const createPasswordConfirmation = (window: OwnWindow, askSecret: AskSecret) => {
  let given = false;
  return async (main: Frame): Promise<boolean> => {
    if (given) return false;
    const submitsTo = await window.run(main, () =>
      globalThis.agenticSecrets!.onlyAsksPassword() ? globalThis.agenticSecrets!.loginFields().submitsTo : null,
    );
    if (submitsTo === null) return false;
    given = true;
    const answer = await askSecret("password", main.origin, submitsTo);
    if (answer.status !== "value") return false;
    return (await window.run(main, (password) => globalThis.agenticSecrets!.fillLogin({ password }), answer.value)) ?? false;
  };
};

/**
 * The secret is saved before the site is told about it, so the account can never demand codes nobody has.
 * The code is sent once only: many sites follow up with a code field that turns the protection off again.
 */
export const enableTwoFactor = async (
  url: string,
  clicks: string[],
  finishClicks: string[],
  app: Pick<App, "mayClick" | "storeSetup" | "storeRecoveryCodes" | "askSecret">,
  ended: AbortSignal,
): Promise<Outcome> => {
  const window = await openGuidedWindow(url, app.mayClick, ended);
  const presser = createPresser(window, clicks);
  const codesFile = watchCodesFile();
  const finisher = createPresser(window, finishClicks, codesFile.arm);
  const confirmPassword = createPasswordConfirmation(window, app.askSecret);
  const deadline = Date.now() + USER_DEADLINE_MS;
  const codesBefore = new Set<string>();
  let started = clicks.length === 0;
  let stored = false;
  let codeSent = false;
  let progressAt = Date.now();
  let settled = 0;
  let confirmedAt: number | null = null;
  let codesSaved = false;
  let storeAttempts = 0;
  let finishedAt: number | null = finishClicks.length === 0 ? 0 : null;
  let finishStuckSince: number | null = null;
  let focused = false;
  let previousSetup = "";
  let previousCodes = "";
  /** The button that brought up the secret. */
  let opener: string | undefined;
  let presses = 0;

  const close = async (outcome: Outcome): Promise<Outcome> => {
    await window.close();
    return outcome;
  };
  /** Many sites answer a wrong code by starting over, on a page without a code field. */
  const startedOver = async (frames: Frame[]): Promise<boolean> => {
    if (await findSetup(window, frames, true)) return true;
    const label = opener;
    if (label === undefined) return false;
    const seen = await Promise.all(frames.map((frame) => window.run(frame, (name) => globalThis.agenticSecrets!.canClick(name), label)));
    return seen.some((result) => result !== null && result !== "missing");
  };
  const askPerson = async (): Promise<void> => {
    if (focused) return;
    focused = true;
    await window.focus();
  };
  const leaveOpen = async (outcome: Outcome): Promise<Outcome> => {
    await window.focus();
    return outcome;
  };
  const unfinished = (message: string): Outcome => ({ status: "two_factor_unfinished", message });
  /** An accepted code is not enough: some sites turn it on only with the button after the recovery codes. */
  const enabled = async (): Promise<Outcome> => {
    const file = await codesFile.stop();
    if (finishedAt === null) {
      return unfinished(
        `Code accepted, recovery codes ${codesSaved ? "saved" : "NOT saved"}, last button not pressed by Agentic Secret Management` +
          (file === "left" ? ", a file with the codes is still in Downloads" : ""),
      );
    }
    return { status: "two_factor_on", recovery_codes: codesSaved ? "saved" : "not_found", ...(file && { codes_file: file }) };
  };

  while (Date.now() < deadline) {
    await sleep(POLL_MS);
    const view = await window.look();
    if (view.state === "loading") continue;
    if (view.state === "closed") {
      if (confirmedAt !== null) return enabled();
      return stored ? unfinished("The window was closed before the site accepted the code") : { status: "cancelled" };
    }
    if (view.state === "barred") {
      if (confirmedAt !== null) return leaveOpen(await enabled());
      return stored ? leaveOpen(unfinished(view.reason)) : close(view.outcome);
    }
    const { main, frames } = view;

    if (!codeSent) {
      // Lists of orders or devices look the same as recovery codes, which a site gives out once it has accepted a code.
      for (const { code } of await recoveryCodes(window, frames)) codesBefore.add(code);
    }
    if (!stored) {
      const setup = await findSetup(window, frames, started);
      const current = setup?.candidates.join("\n") ?? "";
      if (setup && current === previousSetup) {
        const verdict = await app.storeSetup(setup.frame.origin, setup.candidates);
        if (!verdict.ok) return close({ status: "failed", message: verdict.message });
        stored = true;
        window.keep();
        presser.waitAfresh();
        continue;
      }
      previousSetup = current;
      if (setup) continue;
      if (await confirmPassword(main)) {
        presser.waitAfresh();
        progressAt = Date.now();
        continue;
      }
      const press = await presser.press(frames);
      if (press === "pressed") {
        opener = clicks[presses++];
        started = true;
        progressAt = Date.now();
      }
      if (press === "stuck" || (press === "none_left" && Date.now() - progressAt > PATIENCE_MS)) await askPerson();
      continue;
    }

    if (codeSent && !codesSaved && storeAttempts < MAX_STORE_ATTEMPTS) {
      const found = (await recoveryCodes(window, frames)).filter(({ code }) => !codesBefore.has(code));
      const current = found.map(({ code }) => code).join("\n");
      if (found[0] && current === previousCodes) {
        storeAttempts++;
        const verdict = await app.storeRecoveryCodes(found[0].frame.origin, found.map(({ code }) => code));
        codesSaved = verdict.ok;
        if (!verdict.ok && (verdict.declined || verdict.unknown)) storeAttempts = MAX_STORE_ATTEMPTS;
      }
      previousCodes = current;
    }

    if (confirmedAt === null) {
      const field = await findCodeField(window, frames);
      if (codeSent) {
        const isOpen = field !== null || (await startedOver(frames));
        settled = isOpen ? 0 : settled + 1;
        // The page with the codes may also have a field, for turning it off again.
        if (settled >= SETTLED_POLLS || codesSaved) confirmedAt = Date.now();
        else if (isOpen && Date.now() - progressAt > PATIENCE_MS) await askPerson();
        continue;
      }
      if (!field) {
        const press = await presser.press(frames);
        if (press === "stuck" || press === "none_left") await askPerson();
        continue;
      }
      if ((Date.now() / 1000) % CODE_PERIOD_S > LATE_IN_PERIOD_S) continue;
      const answer = await app.askSecret("otp", field.frame.origin, field.submitsTo);
      if (answer.status !== "value") {
        const reason = answer.status === "failed" ? answer.message : "Agentic Secret Management could not give a code to this page";
        return leaveOpen(unfinished(reason));
      }
      codeSent = true;
      progressAt = Date.now();
      if (!(await window.run(field.frame, (otp) => globalThis.agenticSecrets!.fillLogin({ otp }), answer.value))) {
        await askPerson();
      }
      continue;
    }

    if (!codesSaved) {
      const press = await presser.press(frames);
      if (press !== "none_left" && press !== "stuck") continue;
      // The person may have to move the page on; the codes are saved as soon as they show up.
      if (Date.now() - confirmedAt > RECOVERY_CODES_WAIT_MS) await askPerson();
      finisher.waitAfresh();
      continue;
    }
    if (finishedAt !== null) {
      if (Date.now() - finishedAt > AFTER_LAST_BUTTON_MS) return close(await enabled());
      continue;
    }
    const press = await finisher.press(frames);
    if (press === "none_left") finishedAt = Date.now();
    // Some sites unlock the last button only once the codes have been downloaded.
    if (press !== "stuck") finishStuckSince = null;
    else if (Date.now() - (finishStuckSince ??= Date.now()) > RECOVERY_CODES_WAIT_MS) await askPerson();
  }
  if (confirmedAt !== null) return leaveOpen(await enabled());
  return stored ? leaveOpen(unfinished("The site did not accept the code")) : close({ status: "timed_out" });
};

/** For an account that already has two-factor sign-in on. */
export const saveRecoveryCodes = async (
  url: string,
  clicks: string[],
  app: Pick<App, "mayClick" | "storeRecoveryCodes" | "askSecret">,
  ended: AbortSignal,
): Promise<Outcome> => {
  const window = await openGuidedWindow(url, app.mayClick, ended);
  const presser = createPresser(window, clicks);
  const confirmPassword = createPasswordConfirmation(window, app.askSecret);
  const deadline = Date.now() + USER_DEADLINE_MS;
  const openedAt = Date.now();
  const codesBefore = new Set<string>();
  let clicked = clicks.length === 0;
  let previous = "";
  let focused = false;

  while (Date.now() < deadline) {
    await sleep(POLL_MS);
    const view = await window.look();
    if (view.state === "loading") continue;
    if (view.state === "closed") return { status: "cancelled" };
    if (view.state === "barred") {
      await window.close();
      return view.outcome;
    }
    const codes = await recoveryCodes(window, view.frames);
    if (codes.length === 0 && (await confirmPassword(view.main))) continue;
    if (!clicked) {
      for (const { code } of codes) codesBefore.add(code);
      const press = await presser.press(view.frames);
      if (press === "none_left") clicked = true;
      if (press === "stuck" && !focused) {
        focused = true;
        await window.focus();
      }
      continue;
    }
    const found = codes.filter(({ code }) => !codesBefore.has(code));
    const current = found.map(({ code }) => code).join("\n");
    if (found[0] && current === previous) {
      const verdict = await app.storeRecoveryCodes(found[0].frame.origin, found.map(({ code }) => code));
      if (verdict.ok) {
        await window.close();
        return { status: "recovery_codes_saved", count: found.length };
      }
      await window.focus();
      return { status: "not_saved", message: verdict.message };
    }
    previous = current;
    // The site may ask for the password or a code again first.
    if (!found[0] && !focused && Date.now() - openedAt > RECOVERY_CODES_WAIT_MS) {
      focused = true;
      await window.focus();
    }
  }
  await window.close();
  return { status: "timed_out" };
};

const findSetup = async (
  window: OwnWindow,
  frames: Frame[],
  started: boolean,
): Promise<{ frame: Frame; candidates: string[] } | null> => {
  for (const frame of frames) {
    const setup = await window.run(frame, () => globalThis.agenticSecrets!.twoFactorSetup());
    // A typed-out secret is only a guess, so it counts once the set-up has been opened.
    const candidates = setup?.links.length ? setup.links : started ? (setup?.manual ?? []) : [];
    if (candidates.length > 0) return { frame, candidates };
  }
  return null;
};

const recoveryCodes = async (window: OwnWindow, frames: Frame[]): Promise<{ frame: Frame; code: string }[]> => {
  for (const frame of frames) {
    const codes = await window.run(frame, () => globalThis.agenticSecrets!.recoveryCodes());
    if (codes?.length) return codes.map((code) => ({ frame, code }));
  }
  return [];
};

const findCodeField = async (window: OwnWindow, frames: Frame[]): Promise<{ frame: Frame; submitsTo: string } | null> => {
  for (const frame of frames) {
    const fields = await window.run(frame, () => globalThis.agenticSecrets!.loginFields());
    if (fields?.otp) return { frame, submitsTo: fields.codeSubmitsTo };
  }
  return null;
};
