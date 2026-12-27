#!/bin/sh
# Installs Agentic Secret Management @VERSION@: puts the app in Applications and opens it. Needs no administrator password.
# Source: https://github.com/vectorlens/agentic-secret-management
set -eu

url=@URL@
sha256=@SHA256@

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

# In a function, so that a download cut in half runs nothing.
main() {
    [ "$(uname -s)" = Darwin ] || fail "Agentic Secret Management runs on a Mac."
    [ "$(id -u)" -ne 0 ] || fail "Run this without sudo."
    [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "Agentic Secret Management needs macOS 14 or newer."

    # Accounts without administrator rights have an Applications folder of their own.
    applications=/Applications
    if [ ! -w "$applications" ]; then
        applications=$HOME/Applications
        mkdir -p "$applications"
    fi
    app="$applications/Agentic Secret Management.app"

    work=$(mktemp -d "$applications/.agentic-secret-management.XXXXXX")
    # The earlier app goes back if the new one did not make it.
    trap '[ -e "$app" ] || [ ! -e "$work/old" ] || mv "$work/old" "$app"; rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM

    echo "Downloading Agentic Secret Management..."
    curl -fL --progress-bar --retry 3 --connect-timeout 15 --max-time 600 -o "$work/app.zip" "$url" || fail "The download failed. Check your connection and run the command again."
    [ "$(shasum -a 256 "$work/app.zip" | cut -d' ' -f1)" = "$sha256" ] || fail "The download is damaged. Run the command again."
    ditto -x -k "$work/app.zip" "$work/new"
    codesign --verify --deep --strict "$work/new/Agentic Secret Management.app" || fail "The app is damaged. Run the command again."

    # An open copy finishes what agents are doing, for a few seconds at most.
    running="$app/Contents/MacOS/Agentic Secret Management"
    if pgrep -f "^$running" >/dev/null; then
        pkill -TERM -f "^$running" || true
        waited=0
        while pgrep -f "^$running" >/dev/null; do
            [ "$waited" -lt 20 ] || fail "Quit Agentic Secret Management from the key in the menu bar, then run the command again."
            sleep 1
            waited=$((waited + 1))
        done
    fi
    if [ -e "$app" ]; then mv "$app" "$work/old"; fi
    mv "$work/new/Agentic Secret Management.app" "$app"
    open "$app"
    echo "Agentic Secret Management is in $applications. Its window shows the next steps."
}

main
