# Browser protocol, version 1

Status: implemented on both sides.

```
extension  <-- native messaging -->  relay  <-- Unix socket -->  app
```

Chrome starts a native messaging host itself and talks to it over stdin and stdout. The app is already running, so the host is a small relay from the app bundle. It copies bytes both ways and never parses or logs them.

## Connecting

1. Chrome starts the relay and passes the extension's origin as its first argument.
2. The relay connects to `browser.sock` in the app's support folder (folder 0700, socket 0600). It checks that the other side is the app before it passes anything on, because keys captured from a page travel in that direction. If the app is not running, the relay exits and the extension tries again within a minute.
3. The app checks the relay before it reads a single byte.
4. The extension sends `hello`. Nothing else is accepted before it, and the app closes the connection when it does not come within 5 s.
5. The app answers with its own `hello`, or with `refused` and the end of the connection.

### What the app checks

All of it, on every connection. The process is identified by its audit token (`LOCAL_PEERTOKEN`), not by its number, which can be reused.

- The peer is this app's own relay. Its code hash is that of the relay inside this app's bundle.
- The relay runs with the hardened runtime and without `get-task-allow`, so no other program can have changed it in memory.
- Its parent is a supported browser, by code signature. The parent is read before and after the signature check and must have started before the relay.
- That browser was started only with switches that Chrome gives itself. Otherwise any program could open a genuine browser with its own copy of the extension, or one that can be steered from outside.
- The origin in the relay's arguments is on the list of allowed extensions.

One connection at a time, with up to 5 tasks at once on it. A second one is refused while the first is open, so a later program cannot take over a running task.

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
  | { type: "refused"; reason: "version" | "busy" }
  | { type: "reload" }
  | { type: "start"; taskId: string; mode: "login"; url: string }
  | { type: "start"; taskId: string; mode: "confirm"; url: string }
  | { type: "start"; taskId: string; mode: "signup"; url: string; profile: SignupProfile }
  | { type: "start"; taskId: string; mode: "save"; url: string; clicks: string[]; prefix?: string | null }
  | { type: "start"; taskId: string; mode: "twoFactor"; url: string; clicks: string[]; finishClicks: string[] }
  | { type: "start"; taskId: string; mode: "recoveryCodes"; url: string; clicks: string[] }
  | { type: "secret"; requestId: string; answer: SecretAnswer }
  | { type: "verdict"; requestId: string; verdict: Verdict };

type SecretAnswer =
  | { status: "value"; value: string }
  | { status: "absent" }
  | { status: "site_mismatch"; address: string }
  | { status: "failed"; message: string };

type Verdict = { ok: true } | { ok: false; declined: boolean; unknown?: true; message: string };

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
  | { status: "code_only" }
  | { status: "nothing_to_confirm" }
  | { status: "cancelled" }
  | { status: "timed_out" }
  | { status: "site_mismatch"; origin: string }
  | { status: "failed"; message: string }
  | { status: "not_saved"; message: string }
  | { status: "two_factor_on"; recovery_codes: "saved" | "not_found"; codes_file?: "removed" | "left" }
  | { status: "two_factor_unfinished"; message: string }
  | { status: "recovery_codes_saved"; count: number };
```

- `refused` is followed by the end of the connection. `version`: the app and the extension speak different versions of this protocol. `busy`: another browser profile is connected. The extension tells the person which, in their language, and tries again every minute.
- `reload` comes right after the app's `hello` when the files on disk are a newer version of the extension, at most once per version. The extension reloads itself as soon as no task is running.
- Without a `prefix` the person picks the key even when only one shows up, and may say that it is not the one: the first may be the key's ID.
- In `twoFactor`, only what shows up after the code was sent counts as recovery codes, and a page that offers the set-up again means that the code was refused.
- In `twoFactor` and `recoveryCodes`, `needSecret` for the password is sent at most once, and only for a page with one password field and nothing else to fill in.
- `codes_file` is there when one of `finishClicks` made the site download a file with the recovery codes. The extension deletes only the first file that comes from that site within 10 s of its own press. `left`: it could not.
- `recoveryCodes` as a mode saves the recovery codes of an account that already has two-factor sign-in on.
- `confirm` answers a page that asks a signed-in account who is there. `code_only` ends a `login` on such a page, and `nothing_to_confirm` ends a `confirm` on a page that does not ask.
- `start` is sent only after the person approved, and for `signup` only after the new password is saved.
- `finished` is sent exactly once per task. After it, the app gives that task no more secrets.
- `declined` means a person said no. The extension does not repeat that request.
- `unknown` means that a save may have happened. The extension does not repeat it either.
- `failed` as the answer to `needSecret` ends the task with that message if nothing has been typed yet. Otherwise the window stays for the person to finish.
- `values`, `candidates` and `codes` hold at most 20 texts of at most 8 KB each, so that a page cannot fill a frame. The extension leaves out the rest, except for recovery codes: it does not save an incomplete list.
- Texts taken from a page (`page`, `message`, the account a two-factor secret was made for) are cut to 200 characters.
- `submitted` means the form was sent, not that anyone is signed in.

## Every request gets one answer

The app starts a deadline when it reads a request and answers when it passes, whatever the work behind it is doing. An error is an answer too.

| Request | App answers within | Extension gives up after |
|---|---|---|
| `mayClick` | 10 s | 20 s |
| `needSecret` | 30 s | 45 s |
| `captured`, `twoFactorSetup`, `recoveryCodes` | 180 s, with 100 s of it for the approval window | 200 s |

When a save runs past its deadline, the answer is `unknown`, never that nothing was saved.

An answer to a request the extension already gave up on is dropped.

## When a connection ends

Either side closing ends the relay, and the relay's end closes the other side. So the extension always sees a disconnect, also when the app crashes or quits.

- The app ends every open task of that connection, closes its approval window, forgets the secrets it held for it and tells the agent the task failed. A save already sent to the password manager is checked, not repeated.
- The extension treats waiting requests as refused, and saves among them as `unknown`. It clears and closes the windows of open tasks, except where that would lose something shown or accepted only once: `save` after a click, `twoFactor` once the secret was stored, `signup` once the password was typed. Those stay open for the person.
- Nothing carries over to the next connection. The agent asks again and the person approves again.

## Where a secret may go

The app decides; the extension only reports addresses. Checked for every secret and every frame, not once per task.

- `https` only, plain `http` only on localhost.
- Same port and exactly the same host as the saved address, with or without `www.`.
- When saving a new key, the approved page takes the place of the saved address: the key comes from the site and nothing from 1Password goes to it. The window says when the item has no address of that site.
- The form must send to that same host, to its subdomain when the item's autofill setting allows it, or to any other address saved in the same item.
- When signing in, a one-time code is given only after the password in the same task. A code alone can confirm deleting something, so that takes a `confirm` task with an approval of its own.
- In `confirm`: the code once and the password once, never the username.
- Per task: 20 usernames, 3 passwords, 3 codes, and a new two-factor code once.
- When turning on two-factor sign-in or saving recovery codes: the password once, and never after a new two-factor secret has been saved, because it could then confirm turning the protection off.

## Reading and writing 1Password

The app uses the official 1Password SDK. There is none for Swift, so the SDK for Go runs in a small helper inside the app bundle. Only the app may start it, and it holds no rules of its own: it reads and writes what the app approved.

The command-line tool `op` does not cover this:

| Need | SDK | `op` |
|---|---|---|
| Autofill behavior of an address ("only this host", "never") | read and set | neither |
| Changing a secret in an existing item | yes | only through JSON, which erases a passkey in that item |
| Noticing a changed vault without listing its items | yes | yes |

- An address marked "never" is never filled, and "only this host" is respected. Without such a mark, a form may also send to a subdomain of the saved host.
- An item with a field the SDK reports as unsupported is never written to.
