# Browser protocol, version 1

Status: draft, not implemented yet.

```
extension  <-- native messaging -->  relay  <-- Unix socket -->  app
```

Chrome starts a native messaging host itself and talks to it over stdin and stdout. The app is already running, so the host is a small relay from the app bundle. It copies bytes both ways and never parses or logs them.

## Connecting

1. Chrome starts the relay and passes the extension's origin as its first argument.
2. The relay connects to `browser.sock` in the app's support folder (folder 0700, socket 0600). It checks that the other side is the app before it passes anything on, because keys captured from a page travel in that direction. If the app is not running, the relay exits and the extension tries again within a minute.
3. The app checks the relay before it reads a single byte.
4. The extension sends `hello`. Nothing else is accepted before it.

### What the app checks

All of it, on every connection. The process is identified by its audit token (`LOCAL_PEERTOKEN`), not by its number, which can be reused.

- The peer is this app's own relay. Released builds: same team and the relay's identifier. Builds without a developer certificate: the code hash of the relay inside this app's bundle.
- The relay runs with the hardened runtime and without `get-task-allow`, so no other program can have changed it in memory.
- Its parent is a supported browser, by code signature. The parent is read before and after the signature check and must have started before the relay.
- That browser was not started with `--user-data-dir`, `--load-extension` or `--remote-debugging-*`. Otherwise any program could open a genuine browser with its own copy of the extension.
- The origin in the relay's arguments is on the list of allowed extensions.

One connection at a time. A second one is refused while the first is open, so a later program cannot take over a running task.

This does not stop a program that can already change the person's browser profile on disk. The approval window, which shows the exact address, is the last line there.

## Frames

Four bytes of length in the machine's byte order, then JSON in UTF-8, the same as native messaging. At most 1 MB in either direction. A longer or malformed frame closes the connection.

## Messages

```ts
type ExtensionToApp =
  | { type: "hello"; protocol: 1; version: string }
  | { type: "needSecret"; requestId: string; taskId: string; kind: "username" | "password" | "otp"; origin: string; submitsTo: string }
  | { type: "mayClick"; requestId: string; taskId: string; origin: string }
  | { type: "captured"; requestId: string; taskId: string; origin: string; values: string[]; confirm: boolean }
  | { type: "twoFactorSetup"; requestId: string; taskId: string; origin: string; candidates: string[] }
  | { type: "recoveryCodes"; requestId: string; taskId: string; origin: string; codes: string[] }
  | { type: "finished"; taskId: string; outcome: Outcome };

type AppToExtension =
  | { type: "hello"; protocol: 1 }
  | { type: "incompatible"; message: string }
  | { type: "start"; taskId: string; mode: "login"; url: string }
  | { type: "start"; taskId: string; mode: "signup"; url: string; profile: SignupProfile }
  | { type: "start"; taskId: string; mode: "save"; url: string; clicks: string[]; prefix: string | null }
  | { type: "start"; taskId: string; mode: "twoFactor"; url: string; clicks: string[]; finishClicks: string[] }
  | { type: "secret"; requestId: string; answer: SecretAnswer }
  | { type: "verdict"; requestId: string; verdict: Verdict };

type SecretAnswer =
  | { status: "value"; value: string }
  | { status: "absent" }
  | { status: "site_mismatch"; address: string }
  | { status: "failed"; message: string };

type Verdict = { ok: true } | { ok: false; declined: boolean; message: string };

type SignupProfile = {
  username: string;
  email?: string;
  firstName?: string;
  lastName?: string;
  company?: string;
  phone?: string;
};

type Outcome =
  | { status: "submitted"; page: string }
  | { status: "rejected" }
  | { status: "cancelled" }
  | { status: "timed_out" }
  | { status: "site_mismatch"; origin: string }
  | { status: "failed"; message: string }
  | { status: "not_saved"; message: string }
  | { status: "two_factor_on"; recovery_codes: "saved" | "not_found" }
  | { status: "two_factor_unfinished"; message: string };
```

- `incompatible` is followed by the end of the connection. The extension shows its message to the person and does not retry until it is updated.
- `start` is sent only after the person approved, and for `signup` only after the new password is saved.
- `finished` is sent exactly once per task. After it, the app gives that task no more secrets.
- `declined` means a person said no. The extension does not repeat that request.
- `submitted` means the form was sent, not that anyone is signed in.

## Every request gets one answer

The app starts a deadline when it reads a request and answers when it passes, whatever the work behind it is doing. An error is an answer too.

| Request | App answers within | Extension gives up after |
|---|---|---|
| `mayClick` | 10 s | 20 s |
| `needSecret` | 30 s | 45 s |
| `captured`, `twoFactorSetup`, `recoveryCodes` | 180 s, with 120 s of it for the approval window | 200 s |

When a save runs past its deadline, the answer says that the result is unknown, never that nothing was saved.

An answer to a request the extension already gave up on is dropped.

## When a connection ends

Either side closing ends the relay, and the relay's end closes the other side. So the extension always sees a disconnect, also when the app crashes or quits.

- The app ends every open task of that connection, closes its approval window, forgets the secrets it held for it and tells the agent the task failed. A save already sent to the password manager is checked, not repeated.
- The extension treats waiting requests as refused and closes its windows.
- Nothing carries over to the next connection. The agent asks again and the person approves again.

## Where a secret may go

The app decides; the extension only reports addresses. Checked for every secret and every frame, not once per task.

- `https` only, plain `http` only on localhost.
- Same port and exactly the same host as the saved address, with or without `www.`.
- The form must send to that same host.
- A one-time code is given only after the password in the same task.
- Per task: 20 usernames, 3 passwords, 3 codes, and a new two-factor code once.

## Using 1Password through its command-line tool

| Need | `op` |
|---|---|
| Noticing a changed vault without listing its items | yes, `content_version` in `op vault list` |
| Current one-time code | yes, `op item get --otp` |
| New item without the secret in process arguments | yes, JSON on standard input |
| Autofill behavior of an address ("only this host", "never") | no, it can be neither read nor set |
| Changing a secret in an existing item | risky: JSON is the only way that keeps it out of the arguments, and it erases a passkey in that item |

What follows from it:

- Addresses are always matched by exact host, which is stricter than 1Password's default. An address marked "never fill" cannot be recognised.
- Adding a key, a two-factor secret or recovery codes to an existing item stays off until a test shows that an item with a passkey can be recognised and refused. If it cannot, those writes go through a helper built on an official 1Password SDK.
