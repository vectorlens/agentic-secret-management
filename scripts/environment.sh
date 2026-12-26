# Shared by the other scripts. Works with Xcode and with the Command Line Tools alone.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p build
developer=$(xcode-select -p)
test_flags=()
if [[ $developer == */CommandLineTools ]]; then
    frameworks=$developer/Library/Developer/Frameworks
    test_flags=(-Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
        -Xlinker -rpath -Xlinker "$developer/Library/Developer/usr/lib")
    # An update of the tools can leave old private interfaces behind, which hide newer package settings.
    manifests=$developer/usr/lib/swift/pm
    if compgen -G "$manifests/ManifestAPI/*.swiftmodule/*.private.swiftinterface" >/dev/null; then
        rsync -a --exclude '*.private.swiftinterface' "$manifests/ManifestAPI" "$manifests/PluginAPI" build/manifest-api/
        export SWIFTPM_CUSTOM_LIBS_DIR=$PWD/build/manifest-api
    fi
fi
