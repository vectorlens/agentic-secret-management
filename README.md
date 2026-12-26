# Keychaperone

A macOS app that lets AI agents use your passwords and API keys without seeing them. You approve each use with Touch ID and can check later which agent used what.

Early development. There is no release yet, but it can be built from source.

## What an agent can do

```sh
keychaperone search stripe                      # names only, no approval
keychaperone show "op://Development/Stripe key" # fields without values, no approval
keychaperone run --secret KEY="op://Development/Stripe key/credential" -- ./deploy.sh
```

You approve an item, its vault or everything, once, for a while or until the agent's session ends. Consents live in memory only.

It protects against secrets landing in conversations and against uses you did not expect. It cannot stop a program you approved from passing a secret on, or other software on your Mac that can already change your files.

## Connecting an agent

The command is also an MCP server, so agents find it by themselves. It has three tools: search items, show an item without values, and ask for access. No tool returns a secret; those only reach programs started with `keychaperone run`.

```sh
K=/Applications/Keychaperone.app/Contents/Helpers/keychaperone
claude mcp add --scope user keychaperone -- "$K" mcp
codex mcp add keychaperone -- "$K" mcp
```

- An agent that runs commands in a sandbox has to run `keychaperone run` outside it, or be allowed to connect to `~/Library/Application Support/Keychaperone/socket`. Codex blocks this by default and asks you.
- Consent "until the session ends" belongs to the agent's process. Apps that keep several conversations in one process share it between them.

## Building

Needs macOS 14, Swift 6, Go and 1Password with Settings > Developer > Integrate with 1Password SDKs turned on.

```sh
scripts/test.sh   # all tests, without 1Password
scripts/build.sh  # build/Keychaperone.app
```

The command is in the app, at `Contents/Helpers/keychaperone`.

- [How the browser extension talks to the app](docs/browser-protocol.md)
