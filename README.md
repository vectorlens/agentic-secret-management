# Keychaperone

Use 1Password with Claude Code and Codex without showing them your passwords and API keys. When an agent needs a secret, a window on your Mac says which conversation asks, for what and why. You approve with Touch ID, and the secret goes to the command, not to the conversation.

Keychaperone is a macOS app with an MCP server, a command and a Chrome extension. It sends nothing anywhere: no account, no cloud, no telemetry. [Product page](https://vectorlens.ai/en/keychaperone/)

## What an agent can do

Agents use it through [MCP](#the-mcp-server) or as a command, which is in the app at `Contents/Helpers/keychaperone`:

```sh
keychaperone search stripe                      # names only, no approval
keychaperone show "op://Development/Stripe key" # fields without values, no approval
keychaperone run --secret KEY="op://Development/Stripe key/credential" -- ./deploy.sh
```

With the Chrome extension, an agent can also ask to be signed in to a website, to create an account, to save a new API key or to turn on two-factor codes. The password is typed in a window outside the agent's reach, and only on the site saved in 1Password.

You approve an item, its vault or everything, once, for a while or until the agent's session ends. Consents live in memory only.

It protects against secrets landing in conversations and against uses you did not expect. What it cannot stop is in [SECURITY.md](SECURITY.md#what-it-does-not-stop).

## Installing

```sh
curl -fsSL https://vectorlens.ai/keychaperone/install.sh | sh
```

It puts the app in Applications, without an administrator password, and opens a setup window with four steps:

1. **1Password:** turn on Settings > Developer > Integrate with 1Password SDKs and type your account's name.
2. **Your agents:** connect Claude Code, Codex or both, each with Touch ID. That lets the agent ask and adds the tools to all your projects, in the terminal and in the Claude or ChatGPT app. Conversations that are already open do not see them. Chats on claude.ai and chatgpt.com cannot use it, since they run no commands on your Mac.
3. **Chrome,** if agents should sign in to websites: turn on Developer mode on Chrome's page of extensions and drag the icon there. Developer mode has to stay on.
4. **First use:** requests to paste into a conversation.

Needs macOS 14 or newer and the 1Password app. The setup window opens again from the key in the menu bar.

Only connected agents are answered. The app knows them by the signature of Anthropic or OpenAI on the running program, not by what they say. Any other program, and an agent you have not connected, gets nothing, not even names of items. Disconnecting works at once and takes back what you had allowed.

To make Claude prefer it to other ways of reading 1Password, add a line to `~/.claude/CLAUDE.md`:

> Get secrets from 1Password and sign in to websites through the `keychaperone` MCP tools. Ask for access to all items at once, and run the command the answer gives. If I refuse, do not retry.

**Updating:** run the same command again, then start new agent sessions: the app refuses the command of another version. The app never updates itself.

**Removing:** disconnect the agents in the setup window, remove the extension in Chrome, quit the app and move it to the Trash. Its settings and journal are in `~/Library/Application Support/Keychaperone`. Chrome's note about it is `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/dev.keychaperone.json`.

## The MCP server

| Tool | What it does | Asks you |
| --- | --- | --- |
| `search_items` | Finds items by title, vault, website or tag | no |
| `show_item` | Lists an item's fields, without values | no |
| `request_access` | Asks to use one or more items, with a reason you see in the window | yes |
| `login`, `create_account` | Signs in or signs up on a website, in Chrome | yes |
| `save_secret` | Creates an API key on a website and saves it in 1Password | yes |
| `enable_two_factor`, `save_recovery_codes` | Saves two-factor codes in 1Password | yes |
| `confirm_account`, `wait` | Finish or wait for one of the above | no |

No tool returns a secret. After you agree, the agent runs its command with `keychaperone run`, which puts the secret in that command's environment and hides it in the output.

- An agent that runs commands in a sandbox has to run `keychaperone run` outside it, or be allowed to connect to `~/Library/Application Support/Keychaperone/socket`. Codex blocks this by default.
- Consent "until the session ends" belongs to the agent's process. Apps that keep several conversations in one process share it between them.

## What it cannot do yet

- Other password managers. 1Password sits behind an interface, so another one can be added.
- Passkeys, "Sign in with Google" and codes sent by text message or email. For a code, the sign-in window waits for you to type it.
- Windows and Linux.

## Developing

```sh
scripts/test.sh     # all tests, without 1Password
scripts/build.sh    # build/Keychaperone.app
scripts/release.sh  # build/release: the app for all Macs and its install script
```

Needs Go, Node 24, Swift 6 from Apple's Command Line Tools (`xcode-select --install`) and Playwright's Chromium for the tests.

How to change the code: [CONTRIBUTING.md](CONTRIBUTING.md). How the extension and the app talk: [docs/browser-protocol.md](docs/browser-protocol.md).

A release: raise `version` in `Sources/Shared/Product.swift`, and in `extension/static/manifest.json` when the extension changed, run `scripts/release.sh` and put both files where the page serves them.

- [How the browser extension talks to the app](docs/browser-protocol.md)

## License

[Apache 2.0](LICENSE). Made by [VECTORLENS](https://vectorlens.ai/). 1Password, Anthropic, OpenAI and Google do not make or endorse it; their names belong to them.
