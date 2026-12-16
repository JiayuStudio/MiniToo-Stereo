#!/bin/bash
# Regression assertions for the current implementation, extracted by function name.
# The test doubles replace device, settings and display I/O. No playback or recording.
set -euo pipefail
cd "$(dirname "$0")"
here="$PWD"
cd ../..
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
MINITOO_AUDIT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/minitoo-local-audit.XXXXXX")"
export MINITOO_AUDIT_DIR
tmp="$MINITOO_AUDIT_DIR"
trap 'rm -rf -- "$tmp"' EXIT
# Pull the tested methods straight from the audited files. No machine-specific USB APIs.
awk '/^- .*\)(isOnline:|pairReady|keyForMode:|saveAssignment|matchUSBSpeakers:).*\{$/ {take=1} take {print} /^[}]/ {take=0}' Sources/main.m > "$tmp/Assignments.inc"
awk '/^static .* [*]?(speakerLayout|sameLabels|sameMembers|usbRolesForPorts|usbStereoRoles|validPairFormat|validRoute)\(/ || /^\+ .*\)(preferredUSBRolesForUIDs:|existingLeft:|repairSelectedUSBIfNeeded)/ {take=1} take {print} /^[}]/ {take=0}' Sources/MIDIPair.m > "$tmp/MidipairChecks.inc"
sed '/^int main(void)/,$d' Tests/HardwareVolumeTests.m > "$tmp/MockHardware.inc"
compile_probe() {
    local name="$1"
    shift
    "$DEVELOPER_DIR/usr/bin/clang" -isysroot "$DEVELOPER_DIR/SDKs/MacOSX.sdk" \
       -fobjc-arc -O2 -I "$tmp" -I Sources -I Tests -framework Foundation \
       "$here/$name.m" "$@" -o "$tmp/$name"
}
compile_probe Volume
compile_probe USB
compile_probe Engine -framework CoreAudio -framework AudioToolbox
compile_probe Screens -framework AppKit -framework CoreAudio
compile_probe Spectrum -framework Accelerate -framework CoreAudio
for name in Volume USB Engine Screens Spectrum; do
    echo "[$name]"
    "$tmp/$name"
    if [[ "$name" == Screens ]]; then "$tmp/$name" transitions; fi
done
