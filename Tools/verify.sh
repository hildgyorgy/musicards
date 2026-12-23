#!/bin/zsh

set -euo pipefail

script_directory="${0:A:h}"
repository_root="${script_directory:h}"

cd "$repository_root"

run_step() {
    local description="$1"
    shift

    print "\n==> ${description}"
    "$@"
}

run_step \
    "Checking the Git diff for whitespace errors" \
    git diff HEAD --check

if [[ -n "${VERIFY_BASE_SHA:-}" ]]; then
    run_step \
        "Checking the committed diff for whitespace errors" \
        git diff --check "$VERIFY_BASE_SHA" HEAD --
fi

run_step \
    "Running the UPnP playlist probe tests" \
    python3 -B -m unittest discover -s Tools/UPnP -p 'test_didl_playlist_probe.py'

run_step \
    "Running MusiCards tests on macOS" \
    xcodebuild \
        -workspace "MusiCards.xcworkspace" \
        -scheme "MusiCards" \
        -destination "platform=macOS" \
        test \
        CODE_SIGNING_ALLOWED=NO

run_step \
    "Building MusiCards for iOS" \
    xcodebuild \
        -workspace "MusiCards.xcworkspace" \
        -scheme "MusiCards" \
        -destination "generic/platform=iOS" \
        build \
        CODE_SIGNING_ALLOWED=NO

run_step \
    "Running MusiCards Sync tests on macOS" \
    xcodebuild \
        -workspace "MusiCards.xcworkspace" \
        -scheme "MusiCards Sync" \
        -destination "platform=macOS" \
        test \
        CODE_SIGNING_ALLOWED=NO

print "\nAll verification steps passed."
