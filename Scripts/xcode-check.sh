#!/bin/bash
# Optional argument: directory of the 13 verified files, directly under it.
# Builds the native app and tests on a NEW temporary simulator only.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ] || ! command -v xcodebuild >/dev/null; then
  echo "SKIP: Apple Xcode 26.2+ and iOS Simulator require a Mac. No iOS build or screenshots produced." >&2
  exit 77
fi
pack="${1:-}"
if [ -n "$pack" ]; then
  python3 Scripts/models.py "$pack" --verify
  test "$(shasum -a 256 Verification/Fixtures/room.wav | cut -d ' ' -f 1)" = 16107d43f1971df18a4b28563091bb8151b0b4b3279b53f97f7c99bc800f4311
fi
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
mkdir -p Verification
out="$(mktemp -d "$PWD/Verification/Xcode-XXXXXXXX")"
echo "Results in $out"
common=(-project Tinglan.xcodeproj -scheme Tinglan -derivedDataPath "$out/DerivedData" -disableAutomaticPackageResolution)
xcodebuild "${common[@]}" -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$out/device-build.log"
# Use installed runtime metadata. Never reinstall over any existing simulator.
runtime_info="$(xcrun simctl list -j | python3 -c '
import json,sys
db=json.load(sys.stdin)
runtimes=[r for r in db["runtimes"] if ".iOS-" in r["identifier"] and r.get("isAvailable",True)]
for r in sorted(runtimes,key=lambda r:tuple(map(int,r["version"].split("."))),reverse=True):
    if int(r["version"].split(".")[0])<17: continue
    support=r.get("supportedDeviceTypes",[])
    phones=[d["identifier"] for d in support if "iPhone" in d.get("name","")]
    if not phones:
        phones=[d["deviceTypeIdentifier"] for d in db["devices"].get(r["identifier"],[]) if "iPhone" in d.get("name","") and "deviceTypeIdentifier" in d]
    if phones:
        print(r["identifier"],phones[0])
        break')"
if [ -z "$runtime_info" ]; then echo "SKIP: no compatible iPhone simulator runtime. Device build finished." >&2; exit 77; fi
read -r runtime phone <<< "$runtime_info"
echo "Simulator: $runtime / $phone"
device="$(xcrun simctl create "Tinglan-validation-$$" "$phone" "$runtime")"
cleanup_simulator() {
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
  xcrun simctl delete "$device" >/dev/null 2>&1 || true
}
trap cleanup_simulator EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
sim=(-configuration Debug -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO)
xcodebuild "${common[@]}" "${sim[@]}" -resultBundlePath "$out/Tinglan.xcresult" \
  -skip-testing:TinglanUITests/TinglanModelUITests test 2>&1 | tee "$out/test.log"
xcrun xcresulttool export attachments --path "$out/Tinglan.xcresult" --output-path "$out/screens"
if [ -n "$pack" ]; then
  app="$out/DerivedData/Build/Products/Debug-iphonesimulator/Tinglan.app"
  identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
  xcrun simctl install "$device" "$app"
  data="$(xcrun simctl get_app_container "$device" "$identifier" data)"
  test -n "$data" && test -d "$data" || exit 1
  support="$data/Library/Application Support"
  mkdir -p "$support/TinglanEvidence" "$support/TinglanModels/bundle-1.0.0"
  cp Verification/Fixtures/room.wav "$support/TinglanEvidence/room.wav"
  python3 - "$pack" "$support/TinglanModels/bundle-1.0.0" <<'PY'
import json,shutil,sys
from pathlib import Path
for row in json.loads(Path("Resources/Models.json").read_text())["assets"]:
    shutil.copyfile(Path(sys.argv[1])/row["file"],Path(sys.argv[2])/row["file"])
PY
  xcodebuild "${common[@]}" "${sim[@]}" -resultBundlePath "$out/Models.xcresult" \
    -only-testing:TinglanUITests/TinglanModelUITests test-without-building 2>&1 | tee "$out/model-test.log"
  grep -E 'testSyntheticWaveThroughActualLocalModels.*passed' "$out/model-test.log" >/dev/null
  xcrun xcresulttool export attachments --path "$out/Models.xcresult" --output-path "$out/real-models"
else
  echo "No pack supplied. Skipped optional real-model UI test."
fi
echo "See $out for build logs, XCTest results and synthetic-input screenshots."
