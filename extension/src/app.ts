import type { SecretAnswer, SecretKind, Verdict } from "./protocol.ts";

export type AskSecret = (kind: SecretKind, origin: string, submitsTo: string) => Promise<SecretAnswer>;

/** What a task may ask of the app. */
export type App = {
  askSecret: AskSecret;
  mayClick: (origin: string) => Promise<Verdict>;
  storeKey: (origin: string, values: string[], confirm: boolean) => Promise<Verdict>;
  /** Saves the secret in 1Password, which from then on computes the codes. */
  storeSetup: (origin: string, candidates: string[]) => Promise<Verdict>;
  storeRecoveryCodes: (origin: string, codes: string[]) => Promise<Verdict>;
};
