# Agentic Secret Management

Password and secret management for the agentic era: 1Password for Claude Code, Codex and Antigravity, with you in control.

If you are tired of approving 1Password prompts without seeing what the agent wants, try this:

- **Agents look up names on their own.** An agent you connected can search item names, and only names, without asking you.
- **You choose what and for how long.** One item, a vault or all of 1Password; once, for a while or until the session ends. You approve with Touch ID.
- **Every request comes with the details:** which agent, from which project and session, its reason and your last message to it.
- **A doubtful request gets a yellow triangle.** Turn on the check in the setup window, and a small model of the agent that asks, Claude Haiku or GPT-6-Luna, looks at each request before you do. If it does not fit the task, the window says why. You still decide.
- **Every request is in an audit log** on your Mac, a plain file that you or another agent can go through.

The secret goes to the command, not to the conversation.

It is a macOS app with an MCP server, a command and a Chrome extension. No account, no cloud, no telemetry. [Product page](https://vectorlens.ai/en/agentic-secret-management/)

## What an agent can do

Agents use it through [MCP](#the-mcp-server) or as a command, which is in the app at `Contents/Helpers/agentic-secret-management`:

```sh
agentic-secret-management search stripe                      # names only, no approval
agentic-secret-management show "op://Development/Stripe key" # fields without values, no approval
agentic-secret-management run --secret KEY="op://Development/Stripe key/credential" -- ./deploy.sh
```

With the Chrome extension, an agent can also ask to be signed in to a website, to create an account, to save a new API key or to turn on two-factor codes. The password is typed in a window outside the agent's reach, and only on the site saved in 1Password.

You approve items or whole vaults once, for a while or until the agent's session ends; all of 1Password for an hour at most. Consents live in memory only.

How it protects your secrets: [SECURITY.md](SECURITY.md).

## Installing

```sh
curl -fsSL https://github.com/vectorlens/agentic-secret-management/releases/latest/download/install.sh | sh
```

The [script](scripts/install.sh) downloads the app from the [latest release](https://github.com/vectorlens/agentic-secret-management/releases/latest), checks its SHA-256, puts it in Applications without an administrator password and opens it. To build the app yourself instead, see [Developing](#developing).

The setup window has four steps:

1. **1Password:** turn on Settings > Developer > Integrate with 1Password SDKs and type your account's name.
2. **Your agents:** connect Claude Code, Codex and the Antigravity app, each with Touch ID. That lets the agent ask and adds the tools to all your projects, in the terminal and in the Claude or ChatGPT app. Then start a new conversation. If Antigravity is open, quit it and open it again once.
3. **Chrome,** if agents should sign in to websites: turn on Developer mode on Chrome's page of extensions and drag the icon there. Developer mode has to stay on.
4. **First use:** requests to paste into a conversation.

Needs macOS 14 or newer and the 1Password app. The setup window opens again from the key in the menu bar.

Only connected agents are answered. The app knows them by the signature of Anthropic, OpenAI or Google on the running program, not by what they say. Everyone else is turned away. Disconnecting works at once and takes back what you had allowed.

Connected agents learn from the MCP server when and how to use it. To make it a rule of your own as well, add a line to `~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md` or `~/.gemini/GEMINI.md`:

> Get secrets from 1Password and sign in to websites through the `agentic-secret-management` MCP tools. Ask for access to all items at once, and run the command the answer gives. If I refuse, do not retry.

**Updating:** run the same command again, then start new agent sessions: the app refuses the command of another version. The app never updates itself.

**Removing:** disconnect the agents in the setup window, remove the extension in Chrome, quit the app and move it to the Trash. Its settings and journal are in `~/Library/Application Support/Agentic Secret Management`. Chrome's note about it is `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/ai.vectorlens.agenticsecretmanagement.json`.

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

No tool returns a secret. After you agree, the agent runs its command with `agentic-secret-management run`, which puts the secret in that command's environment and hides it in the output.

- An agent that runs commands in a sandbox has to run `agentic-secret-management run` outside it, or be allowed to connect to `~/Library/Application Support/Agentic Secret Management/socket`. Codex blocks this by default.
- Consent "until the session ends" belongs to the agent's process. Apps that keep several conversations in one process, such as Antigravity, share it between them until they quit.

## Developing

```sh
scripts/test.sh     # all tests, without 1Password
scripts/build.sh    # build/Agentic Secret Management.app
scripts/release.sh  # build/release: the app for all Macs and its install script
```

Needs Go, Node 24, Swift 6 from Apple's Command Line Tools (`xcode-select --install`) and Playwright's Chromium for the tests.

How to change the code: [CONTRIBUTING.md](CONTRIBUTING.md). How the extension and the app talk: [docs/browser-protocol.md](docs/browser-protocol.md).

A release: raise `version` in `Sources/Shared/Product.swift`, and in `extension/static/manifest.json` when the extension changed, merge, then push the tag `v<version>`. GitHub builds the app, attests which commit it comes from and publishes the release.

## License

[Apache 2.0](LICENSE). Made by [VECTORLENS](https://vectorlens.ai/). 1Password, Anthropic, OpenAI and Google do not make or endorse it; their names belong to them.
