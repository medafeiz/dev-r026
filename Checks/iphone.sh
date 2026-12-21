#!/bin/bash
set -euo pipefail
sudo xcode-select -s /Applications/Xcode_26.3.app/Contents/Developer
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
if ! xcrun --sdk iphoneos metal -v; then
  xcodebuild -downloadComponent MetalToolchain
fi
command -v xcodegen || brew install xcodegen
xcrun swiftc -O Phase00/World.swift Phase00/Reference.swift Checks/main.swift -o "$RUNNER_TEMP/checks"
"$RUNNER_TEMP/checks" | tee portable.log
cd Phase00
mkdir -p Config
xcodegen generate
xcodebuild -project Phase00.xcodeproj -scheme Phase00 -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO TARGETED_DEVICE_FAMILY=1 BENCHMARK_SHA="$GITHUB_SHA" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
app=build/DerivedData/Build/Products/Release-iphoneos/Phase00.app
test "$(lipo -archs "$app/Phase00")" = arm64
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.medalightrt.phase00.v12
test "$(plutil -extract BenchmarkSHA raw "$app/Info.plist")" = "$GITHUB_SHA"
test -s "$app/default.metallib"
test ! -e "$app/_CodeSignature"
if codesign -dv "$app" 2>/dev/null; then exit 1; fi
mkdir -p Payload ../delivery
cp -R "$app" Payload/
zip -qr "../delivery/MedalightRT v1.2 Phase 00.ipa" Payload
cd ../delivery
cp ../portable.log .
echo "$GITHUB_SHA" > source.txt
shasum -a 256 *.ipa | tee SHA256SUMS.txt
