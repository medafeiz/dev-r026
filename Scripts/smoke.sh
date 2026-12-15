#!/bin/bash
# Optional raster simulator check. The device archive has already been validated.
set -euo pipefail
xcrun simctl list devices available -j > "$RUNNER_TEMP/devices.json"
phone=$(python3 - "$RUNNER_TEMP/devices.json" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))['devices']
phones = [d for runtime, bucket in devices.items() if 'iOS' in runtime
          for d in bucket if d['name'].startswith('iPhone')]
print(next((d['udid'] for d in phones if d['name']=='iPhone 16 Pro'), phones[-1]['udid']))
PY
)
xcodebuild -quiet -project MedalightRT.xcodeproj -scheme MedalightRT \
  -configuration Release -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath build/Sim EXCLUDED_SOURCE_FILE_NAMES=Transport.metal \
  CODE_SIGNING_ALLOWED=NO build
xcrun simctl boot "$phone"
xcrun simctl bootstatus "$phone" -b
xcrun simctl install "$phone" build/Sim/Build/Products/Release-iphonesimulator/MedalightRT.app
id=com.medalightrt.app
xcrun simctl launch "$phone" "$id"
sleep 6
xcrun simctl io "$phone" screenshot menu.png
xcrun simctl terminate "$phone" "$id"
xcrun simctl launch "$phone" "$id" --observatory
sleep 15
xcrun simctl io "$phone" screenshot observatory.png
data=$(xcrun simctl get_app_container "$phone" "$id" data)
if test -f "$data/Documents/Medalight.log"; then
  cat "$data/Documents/Medalight.log"
  cp "$data/Documents/Medalight.log" simulator.log
fi
grep -Fq 'T03 preserved world through 720-1080-720 raster swaps' simulator.log
grep -Fq 'Raster' simulator.log
find "$data/Library/Application Support/Worlds" -name '*.world' | grep -q world
xcrun simctl terminate "$phone" "$id"
