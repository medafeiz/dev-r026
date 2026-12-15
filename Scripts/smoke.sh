#!/bin/bash
# The device archive is validated and uploaded independently before smoke.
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
xcrun simctl boot "$phone"
xcodebuild -quiet -project MedalightRT.xcodeproj -scheme MedalightRT \
  -configuration Release -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath build/Sim EXCLUDED_SOURCE_FILE_NAMES=Transport.metal \
  CODE_SIGNING_ALLOWED=NO build
xcrun simctl bootstatus "$phone" -b
xcrun simctl install "$phone" build/Sim/Build/Products/Release-iphonesimulator/MedalightRT.app
id=com.medalightrt.app
xcrun simctl launch "$phone" "$id"
sleep 6
xcrun simctl io "$phone" screenshot menu.png
xcrun simctl terminate "$phone" "$id"
data=$(xcrun simctl get_app_container "$phone" "$id" data)
probe=$(uuidgen)
xcrun simctl launch "$phone" "$id" --observatory "$probe"
marker="T03 preserved world through 720-1080-720 raster swaps $probe"
camera="T13 photo and orbit restored player $probe"
log="$data/Documents/Medalight.log"
for attempt in {1..90}; do
  if test -s "$log"; then
    cp "$log" simulator.log
    if grep -Fq "$camera" simulator.log && grep -Fq 'Raster' simulator.log; then break; fi
  fi
  sleep 2
done
xcrun simctl io "$phone" screenshot observatory.png
if ! test -s simulator.log; then
  echo '::error::No simulator rendering log after 180 s'
  exit 1
fi
cat simulator.log
grep -Fq "$marker" simulator.log
grep -Fq "T03 injected failure restored settings, targets and next frame $probe" simulator.log
grep -Fq "$camera" simulator.log
grep -Fq 'Raster' simulator.log
grep -Fq 'T11 Metal sample budgets passed' simulator.log
grep -Fq 'T04 Metal sample positions and depth rejection passed' simulator.log
grep -Fq 'T12 Metal wind passed' simulator.log
cp "$data"/Documents/Medalight-*.png photo.png
sips -g pixelHeight -g pixelWidth photo.png
find "$data/Library/Application Support/Worlds" -name '*.world' | grep -q world
xcrun simctl terminate "$phone" "$id"
