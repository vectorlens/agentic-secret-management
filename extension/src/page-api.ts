import type { SignupProfile } from "./protocol.ts";

export type LoginFields = { username: boolean; password: boolean; otp: boolean; submitsTo: string; codeSubmitsTo: string };
export type LoginValues = { username?: string; password?: string; otp?: string };

export type ClickResult = "clicked" | "missing" | "ambiguous";
/** `shown` is readable on the page; `hidden` sits in a masked field. */
export type KeyTexts = { shown: string[]; hidden: string[] };

type PageApi = {
  loginFields(): LoginFields;
  /** False when nothing was sent, so a person has to finish. */
  fillLogin(values: LoginValues): Promise<boolean>;
  needsNewPassword(): boolean;
  hasSignupFields(): boolean;
  signupSubmitsTo(): string;
  /** A code from an email, a CAPTCHA or another check stands between the form and the account. */
  waitsForPerson(): boolean;
  /** The page has a password field and nothing else to fill in. */
  onlyAsksPassword(): boolean;
  /** Password fields only of the kind that set or change a password. */
  onlySetsPassword(): boolean;
  hasNewPasswordField(): boolean;
  fillSignup(profile: SignupProfile, password: string | null): void;
  clearSecrets(): void;
  canClick(label: string): ClickResult;
  click(label: string): Promise<ClickResult>;
  keyTexts(prefix: string | null): KeyTexts;
  /** `links` carry the whole set-up (link or QR code); `manual` is the secret written out for typing. */
  twoFactorSetup(): Promise<{ links: string[]; manual: string[] }>;
  recoveryCodes(): string[];
  /** Whether the person has pressed a button in this document. */
  personClicked(): boolean;
};

declare global {
  var agenticSecrets: PageApi | undefined;
  /** Built into Chrome on macOS, but missing from TypeScript's own types. */
  class BarcodeDetector {
    constructor(options: { formats: "qr_code"[] });
    detect(source: ImageBitmapSource): Promise<{ rawValue: string }[]>;
  }
}
