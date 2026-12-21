#!/bin/bash
set -euo pipefail
src=build/DerivedData/Build/Products/Release-iphoneos/MedalightRT.app
test -d "$src"
mkdir -p build/Release
archive="build/Release/medaLightRT v1.2 — Radiance Cache.ipa"
stage=$(mktemp -d)
mkdir "$stage/Payload"
ditto "$src" "$stage/Payload/MedalightRT.app"
ditto -c -k --keepParent "$stage/Payload" "$archive"
check=$(mktemp -d)
unzip -t "$archive" > validation.log
unzip -q "$archive" -d "$check"
app="$check/Payload/MedalightRT.app"
plist="$app/Info.plist"
plutil -lint "$plist"
readkey() { plutil -extract "$1" raw -o - "$plist"; }
test "$(readkey CFBundleIdentifier)" = com.medalightrt.app
test "$(readkey CFBundleDisplayName)" = medaLightRT
test "$(readkey CFBundleShortVersionString)" = 1.2
test "$(readkey CFBundleVersion)" = 11
if grep -Eq '(MEDALIGHT|EDITION) +/ +[0-9]+\.[0-9]+' App/MedalightRTApp.swift; then
    echo "Version labels must use AppVersion.display" >&2
    exit 1
fi
test "$(readkey MinimumOSVersion)" = 18.0
test "$(readkey CFBundleExecutable)" = MedalightRT
test "$(readkey DTPlatformName)" = iphoneos
python3 - "$plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as handle:
    family = plistlib.load(handle)['UIDeviceFamily']
if family != [1]:
    raise SystemExit(f"Expected iPhone-only UIDeviceFamily, got {family}")
print("T16 device package supports iPhone", family)
PY
test "$(lipo -archs "$app/MedalightRT")" = arm64
test -x "$app/MedalightRT"
test -s "$app/default.metallib"
grep -aq updateRadiance "$app/default.metallib"
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
{
  file "$app/MedalightRT"
  plutil -p "$plist"
  xcrun vtool -show-build "$app/MedalightRT"
  shasum -a 256 "$archive"
} | tee -a validation.log
