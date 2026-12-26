# Security

## Reporting a problem

Report it privately: **Security > Report a vulnerability** in this repository. Please do not open a public issue, and do not put real secrets in the report. Only the newest release gets fixes.

## What it protects

- **Secrets stay out of conversations.** No tool returns one. A command gets it in its environment, and its output is masked.
- **Nothing is used without you.** Every item, website and saved key needs your approval, for once, a while or a session. Consents live in memory only.
- **Only agents you connected can ask.** The app checks the signature of the running program, not its name. Others get nothing, not even names of items.
- **A password goes only to the saved site,** over https, to exactly the host saved in 1Password, and to a form that sends it there or where the item allows.
- **A journal** in `~/Library/Application Support/Keychaperone/journal` says which agent asked for what, when, and what you answered. It never holds a secret.

## What it does not stop

- **A program you approved.** It has the secret and can pass it on. The window names the program that gets it, or says that any command of the agent does.
- **A script that a connected agent runs.** It looks like that agent, so it can use what you allowed the agent. Allow single items rather than whole vaults.
- **Changed output.** Masking finds the secret as it is. A command that encodes it first, for example in Base64, can still print it.
- **Other software on your Mac that runs as you.** It can change your files, the app's settings and your browser profile.
- **Programs you let into Chrome.** With View > Developer > Allow JavaScript from Apple Events on, any program can read Chrome's pages, the sign-in window included. The setup window says so when it is on. Another extension with access to all sites can read them too.
- **An agent after signing in.** It can do on that site whatever you can.
- **Logins saved for `localhost`.** Any program can answer on a local port, so do not reuse a real password there.
- **Pages that ask for the password to confirm something,** such as deleting an account. They look like a sign-in, so check the address in the window.

## Builds

Released builds are not signed with an Apple developer certificate yet. The install script comes over https and checks the SHA-256 of the app before it installs it. You can build the app yourself with `scripts/build.sh`.
