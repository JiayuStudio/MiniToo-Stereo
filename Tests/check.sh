#!/bin/bash
# Run offline tests only. The Zstandard pixel round-trip runs in build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
compiler="$DEVELOPER_DIR/usr/bin/clang"
flags=(-isysroot "$DEVELOPER_DIR/SDKs/MacOSX.sdk" -mmacosx-version-min=14.0 -fobjc-arc -O2 -ISources -framework Foundation)
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
run_test() {
    local name="$1"
    shift
    "$compiler" "${flags[@]}" "Tests/$name.m" "$@" -o "$work/$name"
    "$work/$name"
}
run_test RenderTests Sources/PairHardwareVolume.m -framework CoreAudio -framework AudioToolbox
run_test HardwareVolumeTests
run_test DirectVolumeTests
run_test DirectKeysTests -framework AppKit
Tests/PickerCheck.sh
Tests/sync-check.sh
Tests/Regression/replay.sh
