#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
temp="$(mktemp -d "${TMPDIR:-/tmp}/MiniToo-Picker.XXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
flags=(-isysroot "$DEVELOPER_DIR/SDKs/MacOSX.sdk" -mmacosx-version-min=14.0 -fobjc-arc -Wall -Wextra -Wno-unused-parameter -ISources)
"$DEVELOPER_DIR/usr/bin/clang" "${flags[@]}" -fsyntax-only Sources/BluetoothPicker.m
"$DEVELOPER_DIR/usr/bin/clang" "${flags[@]}" -O2 Tests/PickerTests.m -framework AppKit -o "$temp/picker"
"$temp/picker"
