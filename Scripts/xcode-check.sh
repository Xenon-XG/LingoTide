#!/bin/bash
# Run locally with an optional directory containing all three verified packs.
# Hosted CI runs the very same stages separately to bound hangs and keep results.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ] || ! command -v xcodebuild >/dev/null; then
  echo "SKIP: Apple Xcode 26.2+ and iOS Simulator require a Mac. No iOS build or screenshots produced." >&2
  exit 77
fi
stage=all
sim_name="Tinglan-validation-$$"
if [ "${1:-}" = --ci-step ]; then
  test "${GITHUB_ACTIONS:-}" = true && test "${RUNNER_ENVIRONMENT:-}" = github-hosted || exit 2
  stage="$2"
  shift 2
  sim_name="Tinglan-validation-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
  case "$stage" in device|simulator|launch|core|ui|models|upgrade|cleanup) ;; *) exit 2 ;; esac
fi
pack="${1:-}"
verify_pack() {
  python3 Scripts/models.py "$pack" --pair all --verify
  test "$(shasum -a 256 Verification/Fixtures/japanese.wav | cut -d ' ' -f 1)" = 7431916c1d920ba255daf1615a8e3c755081717d493c77f2af3996b31dcb13dc
  test "$(shasum -a 256 Verification/Fixtures/tagalog.wav | cut -d ' ' -f 1)" = de97f82b0ab4f41701c96596724e3cd018318d6d9710a818ed0b85eb210f483d
  test "$(shasum -a 256 Verification/Fixtures/room.wav | cut -d ' ' -f 1)" = 16107d43f1971df18a4b28563091bb8151b0b4b3279b53f97f7c99bc800f4311
}
if [ "$stage" = all ] && [ -n "$pack" ]; then verify_pack; fi

cleanup_simulator() {
  # Check both UUID and the per-run name before touching a simulator.
  if [ -z "${device:-}" ]; then return; fi
  if ! xcrun simctl list devices -j | python3 -c '
import json, sys
all_devices = json.load(sys.stdin)["devices"].values()
owned = any(d["udid"] == sys.argv[1] and d["name"] == sys.argv[2] for group in all_devices for d in group)
sys.exit(0 if owned else 1)' "$device" "$sim_name"; then
    echo "SKIP: disposable simulator no longer present or ownership check failed." >&2
    return
  fi
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
  xcrun simctl delete "$device" >/dev/null
}
device=""
if [ "$stage" != all ]; then device="${TINGLAN_SIM_ID:-}"; fi
if [ "$stage" = cleanup ]; then cleanup_simulator; exit 0; fi

if [ "$stage" = all ] || [ "$stage" = device ]; then
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-version
  mkdir -p Verification
  out="$(mktemp -d "$PWD/Verification/Xcode-XXXXXXXX")"
  echo "Results in $out"
  if [ "$stage" != all ]; then echo "TINGLAN_OUT=$out" >> "$GITHUB_ENV"; fi
else
  out="${TINGLAN_OUT:?No Xcode result directory}"
  [[ "$out" == "$PWD"/Verification/Xcode-* && -d "$out" ]] || exit 2
fi
common=(-project Tinglan.xcodeproj -scheme Tinglan -derivedDataPath "$out/DerivedData" -disableAutomaticPackageResolution)
if [ "$stage" = all ] || [ "$stage" = device ]; then
  echo "Stage: unsigned device build"
  xcodebuild "${common[@]}" -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$out/device-build.log"
  if [ "$stage" != all ]; then exit 0; fi
fi
if [ "$stage" = all ] || [ "$stage" = simulator ]; then
  echo "Stage: create temporary simulator"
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
  device="$(xcrun simctl create "$sim_name" "$phone" "$runtime")"
  if [ "$stage" = all ]; then
    trap cleanup_simulator EXIT
  else
    echo "TINGLAN_SIM_ID=$device" >> "$GITHUB_ENV"
  fi
  xcrun simctl boot "$device"
fi
test -n "$device"
sim=(-configuration Debug -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO)
app="$out/DerivedData/Build/Products/Debug-iphonesimulator/Tinglan.app"
if [ "$stage" = all ] || [ "$stage" = simulator ]; then
  echo "Stage: build app and tests for simulator"
  xcodebuild "${common[@]}" "${sim[@]}" build-for-testing 2>&1 | tee "$out/sim-build.log"
  test -d "$app"
  if [ "$stage" != all ]; then exit 0; fi
fi

identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
if [ "$stage" = all ] || [ "$stage" = launch ]; then
  echo "Stage: wait for iOS and install app"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" "$app"
  echo "Stage: normal launch without test overrides"
  xcrun simctl launch "$device" "$identifier"
  # Keep the clean simulator open long enough to render the initial view.
  sleep 6
  xcrun simctl io "$device" screenshot --type=png "$out/first-launch.png"
  test -s "$out/first-launch.png"
  xcrun simctl terminate "$device" "$identifier"
  echo "Stage: normal launch captured"
fi
run_suite() {
  local suite="$1" selection="$2" log="$3" allowance="$4"
  echo "Stage: test $suite"
  xcodebuild "${common[@]}" "${sim[@]}" -resultBundlePath "$out/$suite.xcresult" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance "$allowance" \
    -maximum-test-execution-time-allowance "$allowance" \
    "-only-testing:$selection" test-without-building 2>&1 | tee "$out/$log"
}
if [ "$stage" = all ] || [ "$stage" = core ]; then
  run_suite Core TinglanTests core.log 120
fi
if [ "$stage" = all ] || [ "$stage" = ui ]; then
  run_suite Tinglan TinglanUITests/TinglanUITests test.log 180
  xcrun xcresulttool export attachments --path "$out/Tinglan.xcresult" --output-path "$out/screens"
fi
if [ "$stage" = models ] || { [ "$stage" = all ] && [ -n "$pack" ]; }; then
  if [ "$stage" = models ]; then verify_pack; fi
  echo "Stage: stage synthetic clip and verified model pack"
  data="$(xcrun simctl get_app_container "$device" "$identifier" data)"
  test -n "$data" && test -d "$data" || exit 1
  support="$data/Library/Application Support"
  mkdir -p "$support/TinglanEvidence" "$support/TinglanModels/bundle-1.0.0"
  for fixture in room japanese tagalog; do
    cp "Verification/Fixtures/$fixture.wav" "$support/TinglanEvidence/$fixture.wav"
  done
  python3 - "$pack" "$support/TinglanModels/bundle-1.0.0" <<'PY'
import json,shutil,sys
from pathlib import Path
catalog=json.loads(Path("Resources/Models.json").read_text())
rows=catalog["assets"]+[item for extra in catalog["additional"].values() for item in extra]
for row in rows:
    shutil.copyfile(Path(sys.argv[1])/row["file"],Path(sys.argv[2])/row["file"])
PY
  run_suite Models TinglanUITests/TinglanModelUITests model-test.log 300
  grep -E 'testSyntheticWaveThroughActualLocalModels.*passed' "$out/model-test.log" >/dev/null
  xcrun xcresulttool export attachments --path "$out/Models.xcresult" --output-path "$out/real-models"
elif [ "$stage" = all ]; then
  echo "No pack supplied. Skipped optional real-model UI and overwrite tests."
fi
if [ "$stage" = upgrade ] || { [ "$stage" = all ] && [ -n "$pack" ]; }; then
  echo "Stage: verify saved tracks and models before same-ID install"
  xcrun simctl terminate "$device" "$identifier" >/dev/null 2>&1 || true
  python3 Scripts/check-overwrite.py before "$device" "$sim_name" "$identifier" "$out/only-synthetic.digest"
  # Diagnostic simulator build 3 only. The released device IPA stays build 2.
  # Rebuild from identical source, never uninstall or remove the app container.
  sim+=(CURRENT_PROJECT_VERSION=3)
  xcodebuild "${common[@]}" "${sim[@]}" build-for-testing 2>&1 | tee "$out/upgrade-build.log"
  test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")" = 3
  test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" = "$identifier"
  xcrun simctl install "$device" "$app"
  python3 Scripts/check-overwrite.py after "$device" "$sim_name" "$identifier" "$out/only-synthetic.digest"
  run_suite Upgrade TinglanUITests/TinglanUpgradeUITests upgrade.log 240
  xcrun xcresulttool export attachments --path "$out/Upgrade.xcresult" --output-path "$out/after-overwrite"
fi
echo "See $out for build logs, XCTest results and synthetic-input screenshots."
