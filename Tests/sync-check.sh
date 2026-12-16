#!/bin/bash
# Offline checks only. Never start audio or access physical devices.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cc=("$DEVELOPER_DIR/usr/bin/clang" -isysroot "$DEVELOPER_DIR/SDKs/MacOSX.sdk" -mmacosx-version-min=14.0 -fobjc-arc -O2 -I Sources -framework Foundation)
"${cc[@]}" Tests/AcousticDSPTests.m Sources/AcousticDSP.m -framework Accelerate -o "$work/dsp"
"$work/dsp"
for suite in PairLatencyTests AlignLogicTests ObserverLogicTests; do
    "${cc[@]}" "Tests/$suite.m" -o "$work/$suite"
    "$work/$suite"
done
