#!/usr/bin/env python3
"""Export a minimal, synthetic-only record from a disposable iOS simulator."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1]).resolve()
out.mkdir(exist_ok=True, parents=True)
temporary = Path(os.environ["RUNNER_TEMP"])
results = sorted((root / "Verification").glob("Xcode-*"), key=lambda p: p.stat().st_mtime)
images = {".png", ".jpg", ".jpeg", ".heic"}
signal = re.compile(r"^(Stage:|Simulator:|Xcode |Build version |Test Case |Test Suite |\*\* | *Executed |SKIP:)|\berror:|\bwarning:|^xcrun:|^An error was encountered|^Unable to |^Failed to |^The following build commands failed:|^Testing failed:|^Traceback |^Command .+ failed|^ld: |^Undefined symbols|^clang: ")
private = re.compile(r"https?://\S+|[A-Za-z0-9_.+-]+@[A-Za-z0-9_.-]+\.\w+|(?:github_pat_|gh[pousr]_)[\w-]+|(?:authorization|bearer|password|token=|credential)\s*[:=]?.*", re.I)

def clean(line):
    line = line.replace(str(root), "SOURCE").replace(str(temporary), "TEMP")
    line = line.replace(str(Path.home()), "HOME")
    return private.sub("[redacted]", line).replace("::", ": :")[:650]

def diagnostics(log):
    if not log.is_file():
        return []
    lines = dict.fromkeys(clean(s) for s in log.read_text(errors="replace").splitlines() if signal.search(s))
    return list(lines)

all_lines = diagnostics(temporary / "validation.log")
if all_lines:
    (out / "diagnostics.txt").write_text("\n".join(all_lines) + "\n")
    for line in all_lines:
        print("  " + line)
if not results:
    sys.exit("No Xcode output. Check setup in Actions.")
work = results[-1]
facts = {}
first_launch = work / "first-launch.png"
if first_launch.is_file() and not first_launch.is_symlink() and first_launch.stat().st_size:
    shutil.copyfile(first_launch, out / "first-launch.png")

for name, folder in [("Core", None), ("Tinglan", "screens"), ("Models", "real-models"), ("Upgrade", "after-overwrite")]:
    bundle = work / (name + ".xcresult")
    if not bundle.is_dir():
        continue
    dest = out / name
    dest.mkdir(exist_ok=True)
    raw = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)], capture_output=True)
    if raw.returncode == 0:
        info = json.loads(raw.stdout)
        row = {k: info.get(k) for k in ("result", "totalTestCount", "passedTests", "failedTests", "skippedTests")}
        row["devices"] = [{k: d["device"][k] for k in ("modelName", "osVersion", "architecture", "platform") if k in d.get("device", {})}
                          for d in info.get("devicesAndConfigurations", [])]
        facts[name] = row
        (dest / "summary.json").write_text(json.dumps(row, ensure_ascii=False, indent=2))
        print(name, json.dumps(row, ensure_ascii=False))
    if folder is None:
        continue
    frames = work / folder
    if not frames.exists():
        frames = work / (folder + "-diagnostic")
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
                        "--output-path", str(frames)], capture_output=True)
    count = 0
    for file in sorted(frames.rglob("*")):
        if not file.is_file() or file.is_symlink() or file.suffix.lower() not in images:
            continue
        count += 1
        target = dest / "images" / ("%03d" % count + file.suffix.lower())
        target.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(file, target)
    print(name, "image count", count)

with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as s:
    s.write("\n### Swift XCTest and simulator XCUITest\n\n")
    s.write("|Suite|Result|Passed|Failed|Skipped|\n|---|---|---:|---:|---:|\n")
    for name, row in facts.items():
        s.write("|%s|%s|%s|%s|%s|\n" % (name, row["result"], row["passedTests"], row["failedTests"], row["skippedTests"]))
    s.write("\nSynthetic input only. Physical routing and device installation need separate verification.\n")

def require(suite, log, cases, minimum):
    row = facts.get(suite)
    if not row or row["failedTests"] or row["skippedTests"] or (row["passedTests"] or 0) < minimum:
        sys.exit("Check " + suite + " result")
    lines = (work / log).read_text(errors="replace").splitlines()
    for case in cases:
        if not any(case in line and "passed" in line.lower() for line in lines):
            sys.exit("No passing log for " + case)
    if suite != "Core" and not any(p.suffix.lower() in images for p in (out / suite).rglob("*")):
        sys.exit("No screenshots exported for " + suite)

if not (out / "first-launch.png").is_file():
    sys.exit("No normal launch capture")
require("Core", "core.log", ["testInferenceHandoffCanOnlyBeTakenOnce",
                             "testIndependentVoicesVersusDelayedLeakAndMirrors",
                             "testPacedDualFixtureDeliversBothLanguages",
                             "testFullDiskPreflightFailThenPartialAudioAndRetry",
                             "testRecordedTimeAfterPauseAndDifferentSampleRateAndChannel",
                             "test605FinalsSurviveLiveLimitAndReopenForBothSaveChoices",
                             "testDefaultInstallNeverRequestsOptionalWeights",
                             "testFilipinoRequiresExplicitLockAndCannotReuseStaleBinding",
                             "testJapaneseSourceAndEnglishTargetAreSessionSpecific",
                             "testMixedInstructionsKeepCodeNegationTimeAndNumberReviewable",
                             "testMissingTrackRequiresAnExplicitChoiceBeforeSaving",
                             "testLateTextIsAtomicAndCanBeRetriedAfterDiskPressure",
                             "testDraftAndAtomicReplacementsRemainProtectedAndExcluded",
                             "testRapidReopenWaitsForCancelledModelWarmUp"], 79)
require("Tinglan", "test.log", ["testFirstLaunchWithoutOverrides", "testMainEntryAndReview", "testMissingPackNeverStarts", "testDeniedMicrophone",
                                "testDualRoutingAndBinding", "testLargeDynamicType",
                                "testSaveRestartPlaySeekAndDeleteWithoutMicOrModels", "test605FinalsPersistAcrossTermination",
                                "testDiscardAndDamageLeaveNoPlayableFile", "testRecoverInterruptedDraftAfterProcessTermination",
                                "testLanguageSelectionAndExplicitDirection"], 11)
if os.environ.get("WANT_MODELS") == "true":
    require("Models", "model-test.log", ["testSyntheticWaveThroughActualLocalModels",
        "testJapaneseAndEnglishRealModelsBothWays", "testTagalogToEnglishRealModels",
        "testEnglishToTagalogRealModels", "testSaveRealCaptionsAfterPauseAndReprobe"], 5)
    require("Upgrade", "upgrade.log", ["testHistoryAndPlaybackSurviveInPlaceUpgrade"], 1)
    if not all(any(line.startswith("Stage: " + stage + " same-ID install") for line in all_lines)
               for stage in ["before", "after"]):
        sys.exit("Missing model and track evidence from the overwrite test")
