#!/bin/bash
# Builds everything for testing and runs all tests. No 1Password and no windows needed.
set -euo pipefail
source "$(dirname "$0")/environment.sh"

swift build --build-tests "${test_flags[@]}"
(cd helper && go vet ./... && go test -race ./...) & helper=$!
swift test --skip-build "${test_flags[@]}" & rules=$!
python3 Tests/EndToEnd/test.py & path=$!
failed=0
wait $helper || failed=1
wait $rules || failed=1
wait $path || failed=1
exit $failed
