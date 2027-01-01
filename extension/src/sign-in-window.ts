import type { AskSecret } from "./app.ts";
import type { Outcome, SecretKind, SignupProfile } from "./protocol.ts";
import type { LoginFields, LoginValues } from "./page-api.ts";
import { FORM_SIZE, type Frame, openOwnWindow, type OwnWindow, sleep } from "./own-window.ts";

const POLL_MS = 500;
/** Polls without any sign-in field before the site counts as having moved on. */
const SETTLED_POLLS = 4;
/** The same when the form vanished without another page loading, which is just as often a pause. */
const SETTLED_IN_PLACE_POLLS = 10;
/** How long a page may take to show what it asks for. */
const NOTHING_ASKED_POLLS = 16;
const LOGIN_UNATTENDED_MS = 20_000;
const USER_DEADLINE_MS = 10 * 60_000;

const withWindow = async (
  url: string,
  focused: boolean,
  ended: AbortSignal,
  use: (window: OwnWindow) => Promise<Outcome>,
): Promise<Outcome> => {
  const window = await openOwnWindow(url, FORM_SIZE, focused, ended);
  try {
    return await use(window);
  } finally {
    await window.close();
  }
};

type FramedFields = { frame: Frame; fields: LoginFields };

const waitsForPerson = async (window: OwnWindow): Promise<boolean> => {
  for (const frame of await window.frames()) {
    if (await window.run(frame, () => globalThis.agenticSecrets!.waitsForPerson())) return true;
  }
  return false;
};

const findLoginFields = async (window: OwnWindow): Promise<FramedFields | null> => {
  let usernameOnly: FramedFields | null = null;
  for (const frame of await window.frames()) {
    const fields = await window.run(frame, () => globalThis.agenticSecrets!.loginFields());
    if (fields?.password || fields?.otp) return { frame, fields };
    if (fields?.username) usernameOnly ??= { frame, fields };
  }
  return usernameOnly;
};

export const logIn = (url: string, askSecret: AskSecret, ended: AbortSignal): Promise<Outcome> =>
  withWindow(url, false, ended, async (window) => {
    const start = Date.now();
    const used = new Map<SecretKind, string>();
    let handedToUser = false;
    let typed = false;
    let settled = 0;
    let page = "";
    let passwordPage: string | undefined;
    let codeOnly = 0;

    while (Date.now() - start < USER_DEADLINE_MS) {
      await sleep(POLL_MS);
      // `page` is set only once the form is gone, so a filled form that nobody sent counts as cancelled.
      if (!(await window.exists())) return page ? { status: "submitted", page } : { status: "cancelled" };
      if (!handedToUser && Date.now() - start > LOGIN_UNATTENDED_MS) {
        handedToUser = true;
        await window.focus();
      }
      if (!(await window.isLoaded())) continue;

      const [mainFrame] = await window.frames();
      if (!used.has("password") && mainFrame && (await window.run(mainFrame, () => globalThis.agenticSecrets!.onlySetsPassword()))) {
        return { status: "failed", message: "This form registers or changes a password, it does not sign in" };
      }
      const found = await findLoginFields(window);
      const passwordSent = used.has("password");
      if (!found || (passwordSent && !found.fields.password && !found.fields.otp)) {
        if (!passwordSent) continue;
        page = await window.place();
        if (await waitsForPerson(window)) {
          settled = 0;
          if (!handedToUser) await window.focus();
          handedToUser = true;
          continue;
        }
        const movedOn = mainFrame !== undefined && mainFrame.documentId !== passwordPage;
        if (++settled >= (movedOn ? SETTLED_POLLS : SETTLED_IN_PLACE_POLLS)) return { status: "submitted", page };
        continue;
      }
      settled = 0;
      const { frame, fields } = found;
      if (fields.otp && !fields.password && !fields.username && !passwordSent && !typed) {
        // The sign-in form may still be on its way.
        if (++codeOnly >= SETTLED_IN_PLACE_POLLS) return { status: "code_only" };
        continue;
      }

      const passwordDocument = used.get("password");
      if (fields.password && passwordDocument !== undefined && passwordDocument !== frame.documentId) {
        return { status: "rejected" };
      }

      const wanted: SecretKind[] = (["username", "password", "otp"] as const).filter(
        (kind) => fields[kind] && !used.has(kind),
      );
      if (wanted.length === 0) continue;

      const values: LoginValues = {};
      for (const kind of wanted) {
        const answer = await askSecret(kind, frame.origin, fields.submitsTo);
        if (answer.status === "site_mismatch") return { status: "site_mismatch", origin: answer.address };
        if (answer.status === "failed" && !typed) return answer;
        used.set(kind, frame.documentId);
        if (kind === "password") passwordPage = mainFrame?.documentId;
        if (answer.status === "value") values[kind] = answer.value;
      }
      typed ||= Object.keys(values).length > 0;
      // A missing one-time code or an unusual form is left for the person to finish.
      if (!(await window.run(frame, (filled) => globalThis.agenticSecrets!.fillLogin(filled), values))) {
        handedToUser = true;
        await window.focus();
      }
    }
    return { status: "timed_out" };
  });

/** For a page that asks a signed-in account who is there. Types the code and the password at most once each. */
export const confirmIdentity = (url: string, askSecret: AskSecret, ended: AbortSignal): Promise<Outcome> =>
  withWindow(url, false, ended, async (window) => {
    const deadline = Date.now() + USER_DEADLINE_MS;
    const used = new Map<SecretKind, string>();
    let typed = false;
    let leftToPerson = false;
    let quiet = 0;
    let sentFrom: string | undefined;
    let page = "";
    const leave = async (): Promise<void> => {
      if (!leftToPerson) await window.focus();
      leftToPerson = true;
    };

    while (Date.now() < deadline) {
      await sleep(POLL_MS);
      if (!(await window.exists())) return page ? { status: "submitted", page } : { status: "cancelled" };
      if (!(await window.isLoaded())) continue;

      const found = await findLoginFields(window);
      if (!found || (!found.fields.password && !found.fields.otp)) {
        if (await waitsForPerson(window)) {
          quiet = 0;
          // Some sites offer a passkey or their own app first.
          await leave();
          continue;
        }
        quiet += 1;
        if (!typed && !leftToPerson) {
          if (quiet >= NOTHING_ASKED_POLLS) return { status: "nothing_to_confirm" };
          continue;
        }
        page = await window.place();
        const [mainFrame] = await window.frames();
        const movedOn = mainFrame !== undefined && mainFrame.documentId !== sentFrom;
        if (quiet >= (movedOn ? SETTLED_POLLS : SETTLED_IN_PLACE_POLLS)) return { status: "submitted", page };
        continue;
      }
      quiet = 0;
      const { frame, fields } = found;
      if (fields.password && fields.username) return { status: "failed", message: "This page asks to sign in. Use login" };

      const asked = (["password", "otp"] as const).filter((kind) => fields[kind]);
      if (asked.some((kind) => used.has(kind) && used.get(kind) !== frame.documentId) && !leftToPerson) return { status: "rejected" };
      const wanted = asked.filter((kind) => !used.has(kind));
      if (wanted.length === 0) continue;

      const values: LoginValues = {};
      for (const kind of wanted) {
        const answer = await askSecret(kind, frame.origin, kind === "otp" ? fields.codeSubmitsTo : fields.submitsTo);
        if (answer.status === "site_mismatch") return { status: "site_mismatch", origin: answer.address };
        if (answer.status === "failed" && !typed) return answer;
        used.set(kind, frame.documentId);
        if (answer.status === "value") values[kind] = answer.value;
      }
      if (Object.keys(values).length === 0) {
        await leave();
        continue;
      }
      typed = true;
      sentFrom = (await window.frames())[0]?.documentId;
      if (!(await window.run(frame, (filled) => globalThis.agenticSecrets!.fillLogin(filled), values))) await leave();
    }
    return { status: "timed_out" };
  });

/** Fills the form but never submits it: accepting terms and passing bot checks stay with the person. */
export const signUp = (
  url: string,
  profile: SignupProfile,
  askSecret: AskSecret,
  ended: AbortSignal,
): Promise<Outcome> =>
  withWindow(url, true, ended, async (window) => {
    const deadline = Date.now() + USER_DEADLINE_MS;
    let passwordFilled = false;
    const checked = new Set<string>();
    let typed = false;
    /** Documents for which the app failed after something had been typed. */
    const leftToPerson = new Set<string>();
    let settled = 0;
    let page = "";
    let passwordPage: string | undefined;

    while (Date.now() < deadline) {
      await sleep(POLL_MS);
      if (!(await window.exists())) return page ? { status: "submitted", page } : { status: "cancelled" };
      if (!(await window.isLoaded())) continue;

      let passwordVisible = false;
      for (const frame of await window.frames()) {
        const page = await window.run(frame, () => ({
          hasPassword: globalThis.agenticSecrets!.hasNewPasswordField(),
          needsPassword: globalThis.agenticSecrets!.needsNewPassword(),
          hasFields: globalThis.agenticSecrets!.hasSignupFields(),
          submitsTo: globalThis.agenticSecrets!.signupSubmitsTo(),
        }));
        if (!page?.hasFields) continue;
        if (leftToPerson.has(frame.documentId)) {
          passwordVisible ||= page.hasPassword;
          continue;
        }
        if (!checked.has(frame.documentId)) {
          const site = await askSecret("username", frame.origin, page.submitsTo);
          if (site.status === "site_mismatch" && frame.frameId === 0) {
            return { status: "site_mismatch", origin: site.address };
          }
          if (site.status === "failed") {
            if (!typed) return site;
            leftToPerson.add(frame.documentId);
          }
          if (site.status !== "value") continue;
          checked.add(frame.documentId);
        }
        passwordVisible ||= page.hasPassword;
        let password: string | null = null;
        if (page.needsPassword) {
          const answer = await askSecret("password", frame.origin, page.submitsTo);
          if (answer.status === "site_mismatch") {
            return { status: "site_mismatch", origin: answer.address };
          }
          if (answer.status === "failed") {
            if (!typed) return answer;
            leftToPerson.add(frame.documentId);
            continue;
          }
          if (answer.status === "value") password = answer.value;
        }
        typed = true;
        if (password !== null) window.keep();
        await window.run(
          frame,
          (details, secret) => globalThis.agenticSecrets!.fillSignup(details, secret),
          profile,
          password,
        );
        if (password !== null) {
          passwordFilled = true;
          passwordPage = (await window.frames())[0]?.documentId;
        }
      }
      if (!passwordFilled || passwordVisible) {
        settled = 0;
        continue;
      }
      page = await window.place();
      // Still the same document, or a check on the next one: the person finishes, and closing the window says so.
      const [mainFrame] = await window.frames();
      const unfinished = mainFrame?.documentId === passwordPage || (await waitsForPerson(window));
      settled = unfinished ? 0 : settled + 1;
      if (settled >= SETTLED_POLLS) return { status: "submitted", page };
    }
    return { status: "timed_out" };
  });
