#!/bin/bash
# Makes build/Keychaperone.app. SIGN_AS can name a signing certificate; without it the signature is ad hoc.
set -euo pipefail
source "$(dirname "$0")/environment.sh"

value() { sed -n "s/.*static let $1 = \"\(.*\)\"/\1/p" Sources/Shared/Product.swift; }
name=$(value name) command=$(value command) identifier=$(value identifier) version=$(value version)

swift build -c release & app=$!
(cd helper && go build -trimpath -ldflags "-s -w -X main.version=$version" -o "../build/$command-1password" .) & helper=$!
(cd extension && { [ -d node_modules ] || npm ci --ignore-scripts --silent; } && npm run --silent build) & extension=$!
wait $app
wait $helper
wait $extension

bundle=build/$name.app
contents=$bundle/Contents
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
cp .build/release/App "$contents/MacOS/$name"
cp .build/release/CLI "$contents/Helpers/$command"
cp .build/release/Relay "$contents/Helpers/$command-browser"
cp "build/$command-1password" "$contents/Helpers/"
cp -R Resources/* "$contents/Resources/"
rsync -a --delete build/extension/ "$contents/Resources/Extension/"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>pl</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST

sign() { codesign --force --sign "${SIGN_AS:--}" --options runtime "$@"; }
# The helper loads 1Password's own library, which another developer signed.
sign --identifier "$identifier.helper" --entitlements helper.entitlements "$contents/Helpers/$command-1password"
sign --identifier "$identifier.browser" "$contents/Helpers/$command-browser"
sign --identifier "$identifier.command" "$contents/Helpers/$command"
sign --identifier "$identifier" "$bundle"
codesign --verify --deep --strict "$bundle"
# macOS would go on showing the icon of the previous build.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$bundle"
echo "$bundle"
