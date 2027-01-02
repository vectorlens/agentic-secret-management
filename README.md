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

With the Chrome extension, an agent can also ask to be signed in to a website, also with a two-factor code, to answer a site that asks again who is there, to create an account, to save a new API key or to turn on two-factor codes. The password is typed in a window outside the agent's reach, and only on the site saved in 1Password.

You approve items or whole vaults once, for a while or until the agent's session ends; all of 1Password for an hour at most. Consents live in memory only.

How it protects your secrets: [SECURITY.md](SECURITY.md). What it reads, writes and connects to, and how to verify a release: [Check it yourself](#check-it-yourself).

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

**Updating:** run the same command again. Open agent sessions go on with the new version. The app never updates itself.

**Removing:** disconnect the agents in the setup window, remove the extension in Chrome, quit the app and move it to the Trash. Its settings and journal are in `~/Library/Application Support/Agentic Secret Management`. Chrome's note about it is `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/ai.vectorlens.agenticsecretmanagement.json`.

## The MCP server

| Tool | What it does | Asks you |
| --- | --- | --- |
| `search_items` | Finds items by title, vault, website or tag | no |
| `show_item` | Lists an item's fields, without values | no |
| `request_access` | Asks to use one or more items, with a reason you see in the window | yes |
| `change_item` | Changes a username, a title or another plain field, or adds a website, after you see the old and new values | yes |
| `login`, `create_account` | Signs in or signs up on a website, in Chrome | yes |
| `confirm_identity` | Types the two-factor code or the password when a website asks again who is there | yes |
| `save_secret` | Creates an API key on a website and saves it in 1Password | yes |
| `enable_two_factor`, `save_recovery_codes` | Saves two-factor codes in 1Password | yes |
| `confirm_account`, `wait` | Finish or wait for one of the above | no |

No tool returns a secret. After you agree, the agent runs its command with `agentic-secret-management run`, which puts the secret in that command's environment and hides it in the output.

- An agent that runs commands in a sandbox has to run `agentic-secret-management run` outside it, or be allowed to connect to `~/Library/Application Support/Agentic Secret Management/socket`. Codex blocks this by default.
- Consent "until the session ends" belongs to the agent's process. Apps that keep several conversations in one process, such as Antigravity, share it between them until they quit.

## Check it yourself

**What it connects to:** nothing on the internet. The app has no servers, no analytics and no updater. It talks to 1Password's app through [1Password's official SDK](https://github.com/1password/onepassword-sdk-go), to its extension through Chrome's native messaging and to agents through a socket that only your account can open. To see it for yourself:

```sh
lsof -nP -a -i -p "$(pgrep -d, -f 'Agentic Secret Management.app/Contents')"   # prints nothing: no connections
```

With the check of requests on, it starts your own Claude Code or Codex, which asks its model as in any conversation.

**What it reads:**

- your 1Password items: names when an agent searches, values only after you agree
- for the approval window, the title of the Claude Code conversation that asks and your last message in it, from `~/.claude` and `~/Library/Application Support/Claude`
- the MCP servers in the settings of Claude Code, Codex and Antigravity, and Codex's list of models

**What it writes:**

- its settings, its journal and a copy of the extension in `~/Library/Application Support/Agentic Secret Management`
- its own entry among the MCP servers of the agents you connect
- a note that lets Chrome start its helper, in `~/Library/Application Support/Google/Chrome/NativeMessagingHosts`
- logins, keys, two-factor codes and changes of items in 1Password, each after you agree

**Where a release comes from:** GitHub builds it from the tagged commit and signs a statement that says so. With [GitHub's command](https://cli.github.com) you can check a download:

```sh
gh attestation verify agentic-secret-management-*.zip --repo vectorlens/agentic-secret-management
```

**Build it from source:** `scripts/build.sh` makes the same app on your Mac, and `scripts/test.sh` runs all tests without a 1Password account.

**What checks the code:** every change goes through a pull request with all tests, [CodeQL](.github/workflows/codeql.yml) and a [review of its dependencies](.github/workflows/dependencies.yml). [OpenSSF Scorecard](https://scorecard.dev/viewer/?uri=github.com/vectorlens/agentic-secret-management) rates the project's practices every week. Dependencies and build tools are pinned to exact versions. Found a problem? [Report it privately](SECURITY.md).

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
