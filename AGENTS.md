# Agentic Secret Management

- One app process (Swift) owns approvals, rules, the journal and access to the password manager. The command line, the MCP server and the browser extension are clients of it.
- `docs/browser-protocol.md` is the contract between the extension and the app. Change it in the same commit as the code on both sides.
- The product name lives in one constant per language.
- The interface is in English; other languages are translations.
- No secret value in logs, errors, the journal, process arguments or anything an agent can read.
- No names, vaults, domains or data of real users in code, tests, examples or commit messages.
- 1Password is the first source of secrets, behind an interface, through its official SDK. Types from it stay inside that module.
- Tests use hand-written fakes, not mocks.
- The history is meant to be public: no secrets, private names or internal notes in commits, pull requests or files.
- `main` stays releasable. Work in a separate worktree; merge pull requests with rebase only.
- `scripts/test.sh` before every commit. After a change to a window, look at it: `Agentic Secret Management --draw-windows <folder>` draws samples without showing anything.
- `design/icon.svg` is a full square on purpose: with rounded corners or a margin, macOS 26 and later add a gloss that blurs the key. `Resources/AppIcon.icns` is made from it.
- The MCP server (`Sources/CLI/MCP.swift`) is written by hand: the official Swift SDK needs macOS 15 and brings a web server, cryptography and a YAML parser into a program that handles secrets. It speaks the current protocol version and the ones that open with `initialize`.
- After a change to the MCP tools or their descriptions, try them in real Claude Code and Codex conversations against `TestApp`, including a refusal.
- A changed extension needs a higher `version` in its manifest: the app copies it to where Chrome loads it, and reloads it, only when the version differs.
- The setup window looks at what is really there (an answer from 1Password, the agents' settings, a connected extension) and never remembers a click. The one thing it keeps is which agents the person connected with Touch ID (`Admission`); an agent's own settings alone never let it in.
