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

## Building

Needs macOS 14, Swift 6, Go and 1Password with Settings > Developer > Integrate with 1Password SDKs turned on.

```sh
scripts/test.sh   # all tests, without 1Password
scripts/build.sh  # build/Keychaperone.app
```

The command is in the app, at `Contents/Helpers/keychaperone`.

- [How the browser extension talks to the app](docs/browser-protocol.md)
