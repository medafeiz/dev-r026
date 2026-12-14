#!/bin/bash
set -euo pipefail
src=build/DerivedData/Build/Products/Release-iphoneos/MedalightRT.app
test -d "$src"
mkdir -p Payload
ditto "$src" Payload/MedalightRT.app
ditto -c -k --keepParent Payload MedalightRT.ipa
check=$(mktemp -d)
unzip -t MedalightRT.ipa > validation.log
unzip -q MedalightRT.ipa -d "$check"
app="$check/Payload/MedalightRT.app"
plist="$app/Info.plist"
plutil -lint "$plist"
readkey() { plutil -extract "$1" raw -o - "$plist"; }
test "$(readkey CFBundleIdentifier)" = com.medalightrt.app
test "$(readkey MinimumOSVersion)" = 18.0
test "$(readkey CFBundleExecutable)" = MedalightRT
test "$(readkey DTPlatformName)" = iphoneos
test "$(lipo -archs "$app/MedalightRT")" = arm64
test -x "$app/MedalightRT"
test -s "$app/default.metallib"
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
{
  file "$app/MedalightRT"
  plutil -p "$plist"
  xcrun vtool -show-build "$app/MedalightRT"
  shasum -a 256 MedalightRT.ipa
} | tee -a validation.log
