#!/usr/bin/env bash
# Offline Java 17 / Android API 36 build. No Gradle or network access.
set -euo pipefail
usage() {
    printf '%s\n' 'Usage: Android/build.sh [--repo PATH] [--test | --unsigned | --debug]' \
        '  --repo PATH  repository containing Android and Sources' \
        '  --test       only run the offline tests, without an Android SDK' \
        '  --unsigned   produce an aligned APK ready for your signature' \
        '  --debug      sign with a fresh temporary key (default)'
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
mode=debug
while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) [[ $# -ge 2 ]] || fail 'missing repository path'
                root=$(cd "$2" && pwd -P); shift 2 ;;
        --test|--debug|--unsigned) mode=${1#--}; shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [[ -n "${JAVA_HOME:-}" ]]; then
    export PATH="$JAVA_HOME/bin:$PATH"
fi
for app in python3 javac java; do
    command -v "$app" >/dev/null || fail "missing $app"
done
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ "$mode" != test ]]; then
    [[ -d "$sdk" ]] || fail 'set ANDROID_HOME or ANDROID_SDK_ROOT'
    sdk=$(cd "$sdk" && pwd -P)
    tools="$sdk/build-tools/${ANDROID_BUILD_TOOLS_VERSION:-36.0.0}"
    platform="$sdk/platforms/android-36/android.jar"
    [[ -f "$platform" ]] || fail 'missing Android platform 36'
    for app in aapt2 d8 zipalign apksigner; do
        [[ -x "$tools/$app" ]] || fail "missing $app in $tools"
    done
fi

cd "$root/Android"
version=$(python3 - <<'PYVERSION'
import xml.etree.ElementTree as ET
print(ET.parse('AndroidManifest.xml').getroot().attrib['{http://schemas.android.com/apk/res/android}versionName'])
PYVERSION
)
src=src/studio/jiayu/minitoo/stereopair
package=studio.jiayu.minitoo.stereopair
python3 tools/artwork.py
umask 077
tmpbase=$(cd "${TMPDIR:-/tmp}" && pwd -P)
stage=$(mktemp -d "$tmpbase/minitoo-build.XXXXXXXX")
cleanup() {
    # Remove only the directory returned by this build's mktemp.
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
mkdir -p "$stage/test"
suites=(PairingTests PairClockTests StereoDelayTests AcousticsTests OutputTests)
cases=()
for suite in "${suites[@]}"; do cases+=("tests/$suite.java"); done
javac --release 17 -encoding UTF-8 -d "$stage/test" \
    "$src"/{PanelProtocol,PairSelection,PairClock,LocalPcm,StereoDelay,Acoustics,OutputChoice}.java \
    "${cases[@]}"
for suite in "${suites[@]}"; do java -ea -classpath "$stage/test" "$package.$suite"; done
if [[ "$mode" == test ]]; then exit 0; fi

mkdir -p "$stage/generated" "$stage/classes" "$stage/dex"
"$tools/aapt2" compile -o "$stage/resources.zip" res/mipmap-anydpi-v26/launcher.xml \
    res/values/styles.xml res/drawable-xxxhdpi/app_icon.png res/raw/{left,right}_art.bin
"$tools/aapt2" link -I "$platform" --manifest AndroidManifest.xml --min-sdk-version 29 \
    --target-sdk-version 36 --java "$stage/generated" -o "$stage/res.apk" "$stage/resources.zip"
javac --release 17 -encoding UTF-8 -g:none -d "$stage/classes" -classpath "$platform" \
    "$src"/*.java "$stage/generated/studio/jiayu/minitoo/stereopair/R.java"
jar --create --file "$stage/app.jar" -C "$stage/classes" .
"$tools/d8" --release --min-api 29 --lib "$platform" --output "$stage/dex" "$stage/app.jar"
python3 - "$stage" <<'PY'
from pathlib import Path
import sys
import zipfile

stage = Path(sys.argv[1])
with zipfile.ZipFile(stage / "res.apk", "a") as archive:
    for dex in sorted((stage / "dex").glob("classes*.dex")):
        archive.writestr(zipfile.ZipInfo(dex.name), dex.read_bytes(), zipfile.ZIP_DEFLATED)
PY
"$tools/zipalign" -p -f 4 "$stage/res.apk" "$stage/aligned.apk"
artifact="$stage/aligned.apk"
out="dist/MiniTooStereo-$version-unsigned.apk"
if [[ "$mode" == debug ]]; then
    # A temporary key makes the APK installable without sharing any credentials.
    pass="$stage/test.pass"
    store="$stage/test.p12"
    python3 -c 'import secrets; print(secrets.token_hex(32))' > "$pass"
    keytool -genkeypair -noprompt -keystore "$store" -alias androiddebugkey \
        -storetype PKCS12 -storepass:file "$pass" -keypass:file "$pass" \
        -keyalg RSA -keysize 3072 -validity 3650 -dname 'CN=Android Debug,O=Android,C=US'
    artifact="$stage/signed.apk"
    "$tools/apksigner" sign --ks "$store" --ks-key-alias androiddebugkey \
        --ks-pass "file:$pass" --v4-signing-enabled false --out "$artifact" "$stage/aligned.apk"
    "$tools/apksigner" verify --verbose "$artifact"
    out="dist/MiniTooStereo-$version.apk"
fi
"$tools/zipalign" -c -p 4 "$artifact"
"$tools/aapt2" dump permissions "$artifact" > "$stage/permissions.txt"
if grep -Fq 'android.permission.INTERNET' "$stage/permissions.txt"; then
    fail 'unexpected network permission'
fi
python3 - "$artifact" <<'PY'
from pathlib import Path
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    names = archive.namelist()
    for name in names:
        if Path(name).name.casefold() == ".ds_store" or name.lower().endswith(
            (".jks", ".keystore", ".p12", ".pass", ".pem", ".key")
        ):
            raise ValueError("unexpected APK entry " + name)
    if not {"AndroidManifest.xml", "classes.dex", "resources.arsc"} <= set(names) or archive.testzip():
        raise ValueError("incomplete APK")
    for path in ("res/raw/left_art.bin", "res/raw/right_art.bin"):
        if archive.read(path) != Path(path).read_bytes():
            raise ValueError("unexpected artwork " + path)
PY
"$tools/aapt2" dump badging "$artifact" | grep -E "^(package:|minSdkVersion:|sdkVersion:|targetSdkVersion:|application-label:|launchable-activity:)"
mkdir -p dist
mv "$artifact" "$out"
chmod 644 "$out"
python3 - "$out" <<'PY'
import hashlib
from pathlib import Path
import sys
path = Path(sys.argv[1])
print(hashlib.sha256(path.read_bytes()).hexdigest(), path)
PY
