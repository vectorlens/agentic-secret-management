# Keychaperone

A macOS app that lets AI agents use your passwords and API keys without seeing them. You approve each use with Touch ID and can check later which agent used what.

Early development. There is no release yet, so you build it from source.

## What an agent can do

Agents use it through [MCP](#the-mcp-server) or as a command, which is in the app at `Contents/Helpers/keychaperone`:

```sh
keychaperone search stripe                      # names only, no approval
keychaperone show "op://Development/Stripe key" # fields without values, no approval
keychaperone run --secret KEY="op://Development/Stripe key/credential" -- ./deploy.sh
```

You approve an item, its vault or everything, once, for a while or until the agent's session ends. Consents live in memory only.

It protects against secrets landing in conversations and against uses you did not expect. It cannot stop a program you approved from passing a secret on, or other software on your Mac that can already change your files.

## Installing

Needs macOS 14 or newer, the 1Password app, Go, and Swift 6 from Apple's Command Line Tools (`xcode-select --install`).

1. **Let apps use 1Password.** In 1Password, turn on Settings > Developer > Integrate with 1Password SDKs.
2. **Build the app and put it in Applications:**

   ```sh
   git clone https://github.com/vectorlens/keychaperone.git
   cd keychaperone
   scripts/build.sh
   ditto build/Keychaperone.app /Applications/Keychaperone.app
   open /Applications/Keychaperone.app
   ```

   A key appears in the menu bar; there is no Dock icon. Type the name of your 1Password account when the app asks for it. Its menu can also start it when you log in.
3. **Connect Claude Code,** for all your projects:

   ```sh
   claude mcp add --scope user keychaperone -- /Applications/Keychaperone.app/Contents/Helpers/keychaperone mcp
   ```

   This covers Claude Code in the terminal and in the desktop app. Chats on claude.ai cannot use it, since they run no commands on your Mac.
4. **Check it.** `claude mcp get keychaperone` says Connected. Then open a new session, since open ones do not see the tools yet, and ask: "Find my Stripe key in 1Password with Keychaperone". 1Password asks once to let Keychaperone in.

To connect Codex as well: `codex mcp add keychaperone -- /Applications/Keychaperone.app/Contents/Helpers/keychaperone mcp`

To make Claude prefer it to other ways of reading 1Password, add a line to `~/.claude/CLAUDE.md`:

> Get secrets from 1Password through the `keychaperone` MCP tools. Find the items, ask for access to all of them at once, and run the command the answer gives. If I refuse, do not retry.

**Updating:** quit Keychaperone from its menu, move the old app to the Trash, run `git pull` and repeat step 2 from `scripts/build.sh`. Then start new agent sessions: the app refuses the command of another build.

**Removing:** `claude mcp remove --scope user keychaperone`, quit the app and move it to the Trash. Its settings and journal are in `~/Library/Application Support/Keychaperone`.

## The MCP server

| Tool | What it does | Asks you |
| --- | --- | --- |
| `search_items` | Finds items by title, vault, website or tag | no |
| `show_item` | Lists an item's fields, without values | no |
| `request_access` | Asks to use one or more items, with a reason you see in the window | yes |

No tool returns a secret. After you agree, the agent runs its command with `keychaperone run`, which puts the secret in that command's environment and hides it in the output.

- An agent that runs commands in a sandbox has to run `keychaperone run` outside it, or be allowed to connect to `~/Library/Application Support/Keychaperone/socket`. Codex blocks this by default.
- Consent "until the session ends" belongs to the agent's process. Apps that keep several conversations in one process share it between them.

## Developing

```sh
scripts/test.sh   # all tests, without 1Password
scripts/build.sh  # build/Keychaperone.app
```

- [How the browser extension talks to the app](docs/browser-protocol.md)
