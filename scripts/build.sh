#!/bin/bash
# Makes build/Agentic Secret Management.app for this Mac's processor, or for those in ARCHITECTURES ("arm64 x86_64").
# SIGN_AS can name a signing certificate; without it the signature is ad hoc.
set -euo pipefail
source "$(dirname "$0")/environment.sh"

value() { sed -n "s/.*static let $1 = \"\(.*\)\"/\1/p" Sources/Shared/Product.swift; }
name=$(value name) command=$(value command) identifier=$(value identifier) version=$(value version)

read -ra architectures <<< "${ARCHITECTURES:-$(uname -m)}"
products=build/products
swift_build() { swift build -c release --triple "$1-apple-macosx14.0" --scratch-path "$products/$1" --product "$2"; }
go_build() {
    local go_name=${1/x86_64/amd64}
    (cd helper && CGO_ENABLED=1 GOARCH=$go_name go build -trimpath -ldflags "-s -w -X main.version=$version" -o "../$products/$1/helper" .)
}
jobs=()
for architecture in "${architectures[@]}"; do
    (for product in App CLI Relay; do swift_build "$architecture" $product; done) & jobs+=($!)
    go_build "$architecture" & jobs+=($!)
done
(cd extension && { [ -d node_modules ] || npm ci --ignore-scripts --silent; } && npm run --silent build) & jobs+=($!)
for job in "${jobs[@]}"; do wait "$job"; done

bundle="build/$name.app"
contents=$bundle/Contents
rm -rf "build/$name.app"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
# One file for all architectures.
join_all() { (cd "$products" && lipo -create "${architectures[@]/%//$1}" -output "../../$contents/$2"); }
join_all release/App "MacOS/$name"
join_all release/CLI "Helpers/$command"
join_all release/Relay "Helpers/$command-browser"
join_all helper "Helpers/$command-1password"
strip -x "$contents/MacOS/$name" "$contents/Helpers/$command" "$contents/Helpers/$command-browser"
cp -R Resources/* "$contents/Resources/"
cp -R build/extension "$contents/Resources/Extension"
scripts/licenses.sh "$products/${architectures[0]}/helper" > "$contents/Resources/Licenses.txt"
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
