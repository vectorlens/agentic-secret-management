# Security

## Reporting a problem

Report it privately: **Security > Report a vulnerability** in this repository.

## How it protects your secrets

- **Secrets stay out of conversations.** No MCP tool returns one. `agentic-secret-management run` puts it in a command's environment and hides it in the output.
- **You approve.** The window says which conversation asks, for what and why, and names every item. You confirm with Touch ID. Consents live in memory only.
- **Websites and new keys need your approval every time.**
- **Only agents you connected can ask.** The app checks the signature of the running program, not its name.
- **A password goes to the site saved in 1Password,** over https. The app compares the address, not the page or the agent.
- **You see who used what.** The journal in `~/Library/Application Support/Agentic Secret Management/journal` holds the agent, the items and your answer, never a value. It is kept for two weeks.
- **A second look, if you want it.** With the check on, a small model compares each request with your last message before you see it, and a yellow triangle marks one that does not fit. Claude Haiku checks what Claude asks for, GPT-6-Luna what Codex asks for, through your own Claude Code or Codex. The model works without tools and gets the names, the reason and the message, never a secret.
- **No account, no cloud, no telemetry.** The app sends nothing on its own.
