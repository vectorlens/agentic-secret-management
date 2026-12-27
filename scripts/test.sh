#!/bin/bash
# Builds everything for testing and runs all tests. No 1Password and no windows needed, but a Chromium of Playwright.
set -euo pipefail
source "$(dirname "$0")/environment.sh"

helper() { (cd helper && go vet ./... && go test -race ./...); }
path() { python3 Tests/EndToEnd/test.py; }
extension() { (cd extension && { [ -d node_modules ] || npm ci --ignore-scripts; } && npm test); }
# Takes seconds. When a test hangs, says where instead of waiting for ever.
rules() {
    swift test --skip-build ${test_flags[@]+"${test_flags[@]}"} & local tests=$!
    for _ in $(seq 180); do
        kill -0 $tests 2>/dev/null || break
        sleep 1
    done
    if kill -0 $tests 2>/dev/null; then
        echo "The Swift tests hang here:"
        for process in $(pgrep -f "swiftpm-testing-helper.*$PWD|xctest.*$PWD"); do
            sample "$process" 1 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p'
            kill -9 "$process"
        done
    fi
    wait $tests
}

swift build --build-tests ${test_flags[@]+"${test_flags[@]}"}
failed=0
if [ "$(sysctl -n hw.ncpu)" -lt 8 ]; then
    # Side by side they would slow each other down until the tests of time limits fail.
    for group in helper rules path extension; do $group || failed=1; done
else
    running=()
    for group in helper rules path extension; do
        $group & running+=($!)
    done
    for group in "${running[@]}"; do wait "$group" || failed=1; done
fi
exit $failed
