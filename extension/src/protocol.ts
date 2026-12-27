/** The messages of docs/browser-protocol.md. */
export const PROTOCOL = 1;

export type SecretKind = "username" | "password" | "otp";

export type SignupProfile = {
  username: string;
  email?: string;
  firstName?: string;
  lastName?: string;
  company?: string;
  phone?: string;
};

/** Whether the file that a site made of the recovery codes is gone from the disk. */
export type CodesFile = "removed" | "left";

export type Outcome =
  /** Sent, and the site moved on to `page`. Whether it signed anyone in is for the agent to check. */
  | { status: "submitted"; page: string }
  | { status: "rejected" }
  /** `login` was opened on a page that asks a signed-in account for a code alone. */
  | { status: "code_only" }
  | { status: "nothing_to_confirm" }
  | { status: "cancelled" }
  | { status: "timed_out" }
  | { status: "site_mismatch"; origin: string }
  | { status: "failed"; message: string }
  /** The buttons may already have been pressed, so a key can exist that is not in 1Password. */
  | { status: "not_saved"; message: string }
  | { status: "two_factor_on"; recovery_codes: "saved" | "not_found"; codes_file?: CodesFile }
  /** The secret is in 1Password, but the site has not been seen to turn it on. */
  | { status: "two_factor_unfinished"; message: string }
  | { status: "recovery_codes_saved"; count: number };

export type Start =
  | { type: "start"; taskId: string; mode: "login"; url: string }
  | { type: "start"; taskId: string; mode: "confirm"; url: string }
  | { type: "start"; taskId: string; mode: "signup"; url: string; profile: SignupProfile }
  | { type: "start"; taskId: string; mode: "save"; url: string; clicks: string[]; prefix?: string | null }
  | { type: "start"; taskId: string; mode: "twoFactor"; url: string; clicks: string[]; finishClicks: string[] }
  | { type: "start"; taskId: string; mode: "recoveryCodes"; url: string; clicks: string[] };

export type SecretAnswer =
  | { status: "value"; value: string }
  | { status: "absent" }
  | { status: "site_mismatch"; address: string }
  | { status: "failed"; message: string };

export type Verdict =
  | { ok: true }
  /** `unknown`: a save may have happened all the same, so it is never repeated. */
  | { ok: false; declined: boolean; unknown?: true; message: string };

export type Refusal = "version" | "busy";

export type AppToExtension =
  | { type: "hello"; protocol: typeof PROTOCOL }
  | { type: "refused"; reason: Refusal }
  /** The files on disk are a newer version of this extension. */
  | { type: "reload" }
  | Start
  | { type: "secret"; requestId: string; answer: SecretAnswer }
  | { type: "verdict"; requestId: string; verdict: Verdict };

export type Request =
  | { type: "needSecret"; requestId: string; taskId: string; kind: SecretKind; origin: string; submitsTo: string }
  | { type: "mayClick"; requestId: string; taskId: string; origin: string }
  /** New texts on the page that could be the key. With `confirm`, or when there are several, the person decides. */
  | { type: "captured"; requestId: string; taskId: string; origin: string; values: string[]; confirm: boolean }
  | { type: "twoFactorSetup"; requestId: string; taskId: string; origin: string; candidates: string[] }
  | { type: "recoveryCodes"; requestId: string; taskId: string; origin: string; codes: string[] };

export type ExtensionToApp =
  | { type: "hello"; protocol: typeof PROTOCOL; version: string }
  | Request
  | { type: "finished"; taskId: string; outcome: Outcome };
