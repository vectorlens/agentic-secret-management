#!/bin/bash
# Prints the licences of the code inside the given Go program, which have to travel with it.
set -euo pipefail
program=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/../helper"
print() {
    local files
    files=$(find -L "${@:2}" -maxdepth 1 -type f \( -iname 'LICEN[SC]E*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \))
    [ -n "$files" ] || { echo "no licence found for $1" >&2; exit 1; }
    printf '\n\n==== %s ====\n\n' "$1"
    while read -r file; do cat "$file"; done <<< "$files"
}
echo "This app contains the following software."
# Homebrew keeps it one folder higher.
print "Go" "$(go env GOROOT)" "$(go env GOROOT)/.."
go version -m "$program" | awk '$1 == "dep" { print $2 "@" $3 }' | while read -r module; do
    print "$module" "$(go list -m -f '{{.Dir}}' "${module%@*}")"
done
