#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
export LC_ALL=C
export COPYFILE_DISABLE=1
sdk="$DEVELOPER_DIR/SDKs/MacOSX.sdk"
compiler="$DEVELOPER_DIR/usr/bin/clang"
if [[ ! -x "$compiler" || ! -f "$sdk/System/Library/Frameworks/CoreAudio.framework/Headers/AudioHardwareTapping.h" ]]; then
    echo "请安装包含 macOS 14.2 或更高版本 SDK 的独立 Command Line Tools。" >&2
    exit 1
fi
zstd_source="${ZSTD_SOURCE_DIR:-$PWD/vendor/zstd-1.5.7}"
for required in LICENSE lib/zstd.h lib/common lib/compress lib/decompress; do
    if [[ ! -e "$zstd_source/$required" ]]; then
        echo "请将 Zstandard 1.5.7 源码放到 vendor/zstd-1.5.7，或将 ZSTD_SOURCE_DIR 设为包含 lib 和 LICENSE 的源码目录。" >&2
        exit 1
    fi
done
zstd_source="$(cd "$zstd_source" && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/objects" "$stage/volume"
(
    cd "$stage/objects"
    "$compiler" -isysroot "$sdk" -mmacosx-version-min=14.0 -Os -DZSTD_DISABLE_ASM \
        -ffile-prefix-map="$zstd_source"=zstd -I"$zstd_source/lib" -c \
        "$zstd_source"/lib/common/*.c "$zstd_source"/lib/compress/*.c
)

name="MiniToo 双箱立体声 0.3.0"
app="$PWD/build/$name.app"
identifier=studio.jiayu.minitoo.stereopair
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$PWD/dist"
"$compiler" -isysroot "$sdk" -mmacosx-version-min=14.0 -Os -fobjc-arc -Wall -Wextra -Wno-unused-parameter \
    -ffile-prefix-map="$zstd_source"=zstd -ffile-prefix-map="$PWD"=. -I"$zstd_source/lib" \
    -framework AppKit -framework Accelerate -framework IOKit -framework IOBluetooth -framework CoreAudio \
    -framework AudioToolbox -framework AVFoundation -framework CoreMedia -framework CoreGraphics \
    Sources/*.m "$stage"/objects/*.o -o "$app/Contents/MacOS/MiniTooStereo"
cp "$zstd_source/LICENSE" "$app/Contents/Resources/Zstandard-LICENSE.txt"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
python3 -I -B - "$app/Contents/Info.plist" "$identifier" "$name" <<'PY'
import sys, plistlib
from pathlib import Path
path, identifier, name = sys.argv[1:]
info = dict(CFBundleName=name,CFBundleDisplayName=name,CFBundleExecutable="MiniTooStereo",
    CFBundleIdentifier=identifier,CFBundleVersion="14",CFBundleShortVersionString="0.3.0",
    CFBundlePackageType="APPL",CFBundleIconFile="AppIcon",LSMinimumSystemVersion="14.0",
    LSApplicationCategoryType="public.app-category.music",CFBundleDevelopmentRegion="zh_CN",
    NSHighResolutionCapable=True,NSPrincipalClass="NSApplication",LSMultipleInstancesProhibited=True,
    NSAudioCaptureUsageDescription="读取系统播放的声音，将左右声道分别送到两台蓝牙音箱，并在开启小屏频谱时计算频谱。音频仅在内存中处理。",
    NSBluetoothAlwaysUsageDescription="搜索和配对两只 MiniToo，发送左右标记、北京时间和频谱。",
    NSBluetoothPeripheralUsageDescription="配对 MiniToo、更新北京时间和小屏画面。",
    NSMicrophoneUsageDescription="用 Mac 内置麦克风短暂测量两台音箱的校准声，自动补偿左右延迟。测量后立即清除音频。")
Path(path).write_bytes(plistlib.dumps(info))
PY
/usr/bin/codesign --force --sign - --identifier "$identifier" "$app"
/usr/bin/codesign --verify --strict "$app"
# Decode the exact same compressor's output before packaging the app.
(
    cd "$stage/objects"
    "$compiler" -isysroot "$sdk" -mmacosx-version-min=14.0 -Os -DZSTD_DISABLE_ASM \
        -ffile-prefix-map="$zstd_source"=zstd -I"$zstd_source/lib" -c "$zstd_source"/lib/decompress/*.c
)
"$compiler" -isysroot "$sdk" -mmacosx-version-min=14.0 -fobjc-arc -Os -I"$zstd_source/lib" Tests/ScreenSpectrumTests.m \
    "$stage"/objects/*.o -framework Foundation -framework IOBluetooth -o "$stage/screen-check"
"$stage/screen-check"
/usr/bin/ditto --norsrc --noextattr "$app" "$stage/volume/$name.app"
ln -s /Applications "$stage/volume/Applications"
if /usr/bin/find "$stage/volume" -iname .ds_store | /usr/bin/grep -q .; then exit 1; fi
/usr/bin/hdiutil create -quiet -ov -format UDZO -fs HFS+ -volname "$name" -srcfolder "$stage/volume" "$PWD/dist/$name.dmg"
echo "$PWD/dist/$name.dmg"
