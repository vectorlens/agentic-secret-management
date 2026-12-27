#!/bin/bash
# Makes build/release with the app for all Macs and the script that installs it. The argument is the address both will have; by default the GitHub release of this version.
set -euo pipefail
cd "$(dirname "$0")/.."
value() { sed -n "s/.*static let $1 = \"\(.*\)\"/\1/p" Sources/Shared/Product.swift; }
name=$(value name) command=$(value command) version=$(value version)
address=${1:-https://github.com/vectorlens/agentic-secret-management/releases/download/v$version}

ARCHITECTURES="arm64 x86_64" scripts/build.sh
release=build/release
archive=$command-$version.zip
rm -rf build/release
mkdir -p "$release"
ditto -c -k --keepParent "build/$name.app" "$release/$archive"
sum=$(shasum -a 256 "$release/$archive" | cut -d' ' -f1)
sed -e "s|@VERSION@|$version|" -e "s|@URL@|$address/$archive|" -e "s|@SHA256@|$sum|" scripts/install.sh > "$release/install.sh"
ls -l "$release"
