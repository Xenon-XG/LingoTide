#!/usr/bin/env python3
"""Validate only the synthetic meeting and test models on our disposable iOS Simulator."""
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import wave

def need(ok, reason):
    if not ok:
        raise SystemExit("Unexpected simulator state: " + reason)

def digest(path):
    need(path.is_file() and not path.is_symlink(), "missing regular file")
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()

def snapshot(device, name, identifier, version):
    devices = json.loads(sim("list", "devices", "-j"))["devices"]
    need(name.startswith("Tinglan-validation-") and any(
        d["udid"] == device and d["name"] == name and d["state"] == "Booted"
        for group in devices.values() for d in group), "not the disposable test simulator")
    app = Path(sim("get_app_container", device, identifier, "app"))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    need(info["CFBundleVersion"] == version and info["CFBundleIdentifier"] == identifier,
         "bundle identifier or build number")
    data = Path(sim("get_app_container", device, identifier, "data"))
    support = data / "Library/Application Support"
    need(digest(support / "TinglanEvidence/room.wav") ==
         "16107d43f1971df18a4b28563091bb8151b0b4b3279b53f97f7c99bc800f4311", "synthetic input")
    root = support / "TinglanHistory"
    folders = [item for item in root.iterdir() if item.is_dir() and not item.is_symlink()]
    need(len(folders) == 1, "expected exactly one simulator meeting")
    folder = folders[0]
    record = json.loads((folder / "meeting.json").read_text())
    need(not record["unfinished"] and record["retained"] == {"audio": True, "text": True}, "retained tracks")
    tracks = {filename: digest(folder / filename) for filename in ("meeting.json","captions.jsonl","voice.wav")}
    need(record["textDigest"] == tracks["captions.jsonl"] and
         record["audioDigest"] == tracks["voice.wav"], "meeting checksum")
    rows = [json.loads(line) for line in (folder / "captions.jsonl").read_text().splitlines()]
    rows.sort(key=lambda row: row["start"])
    need(len(rows) == 2 and all(r["final"] for r in rows), "two finalized captions")
    need("大家" in rows[0]["original"] and "morning" in rows[0]["translated"].lower() and
         "report" in rows[1]["original"].lower() and "报告" in rows[1]["translated"], "synthetic phrases")
    with wave.open(str(folder / "voice.wav"), "rb") as voice:
        need(voice.getframerate() == 16000 and voice.getnchannels() == 1 and voice.getsampwidth() == 2
             and voice.getnframes() == record["audioFrames"], "recording format")
        for row in rows:
            need(0 <= row["start"] < row["end"] <= voice.getnframes(), "time alignment")
            voice.setpos(row["start"])
            need(any(voice.readframes(row["end"] - row["start"])), "silent interval")
    catalog = json.loads((Path(__file__).resolve().parents[1] / "Resources/Models.json").read_text())
    files = catalog["assets"] + [item for extra in catalog["additional"].values() for item in extra]
    need(len(files) == 31, "asset count")
    for item in files:
        need(digest(support / "TinglanModels/bundle-1.0.0" / item["file"]) == item["sha256"], "model checksum")
    # No recording, transcript or private metadata is exported. The runner keeps
    # only this aggregate digest locally, and the fixed test status in diagnostics.
    return hashlib.sha256(json.dumps(tracks,sort_keys=True).encode("ascii")).hexdigest()

if __name__ == "__main__":
    stage, device, name, identifier, target = sys.argv[1:]
    need(stage in ("before","after"), "stage")
    value = snapshot(device, name, identifier, "2" if stage == "before" else "3")
    if stage == "before":
        with Path(target).open("x") as f:
            f.write(value)
    else:
        need(value == Path(target).read_text(), "the saved meeting changed during update")
    print("Stage: " + stage + " same-ID install, checked 31 models, 2 bilingual captions and PCM audio")
