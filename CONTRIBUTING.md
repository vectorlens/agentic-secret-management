# Contributing

1. For anything larger than a fix, open an issue first.
2. Change the code, with a test for the behavior. The rules of the project are in [AGENTS.md](AGENTS.md), for people and for coding agents.
3. Run `scripts/test.sh`. It needs no 1Password account. Before the first run, fetch the browser for the tests: `cd extension && npm ci --ignore-scripts && npx --no-install playwright-core install chromium`.
4. Open a pull request against `main` that says what changes for the person using the app.

Use made-up names, vaults and domains (`example.com`) everywhere. New dependencies need a good reason: this code handles passwords.

Security problems go to [SECURITY.md](SECURITY.md), not to an issue.

By contributing you agree that your work is under the [Apache 2.0](LICENSE) license.
