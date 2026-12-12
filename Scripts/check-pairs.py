#!/usr/bin/env python3
"""Run the repository's signed-16 synthetic fixtures through the real optional packs."""
import argparse
from array import array
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Verification/Fixtures"
DIGEST = {"japanese": "7431916c1d920ba255daf1615a8e3c755081717d493c77f2af3996b31dcb13dc",
          "tagalog": "de97f82b0ab4f41701c96596724e3cd018318d6d9710a818ed0b85eb210f483d"}

def read(name):
    file = FIXTURES / (name+".wav")
    if hashlib.sha256(file.read_bytes()).hexdigest() != DIGEST[name]:
        raise SystemExit("Unexpected fixture")
    with wave.open(str(file), "rb") as reader:
        if (reader.getsampwidth(), reader.getframerate(), reader.getnchannels()) != (2, 16000, 1):
            raise SystemExit("Unexpected input format")
        data = array("h", reader.readframes(reader.getnframes()))
        if sys.byteorder == "big":
            data.byteswap()
        return data

def write(file, left, right=None):
    # First language on input 1, English on input 2, with 3.5% simulated leakage.
    values = array("h")
    if right is not None:
        for sample in left:
            values.extend((sample, round(0.035 * sample)))
        for sample in right:
            values.extend((round(0.035 * sample), sample))
    else:
        values.extend(left)
    if sys.byteorder == "big":
        values.byteswap()
    with wave.open(str(file), "wb") as writer:
        writer.setnchannels(2 if right is not None else 1)
        writer.setsampwidth(2)
        writer.setframerate(16000)
        writer.writeframes(values.tobytes())

def check(temp, models, pair, source, file, expectations):
    report = temp / "results.json"
    cmd = [ROOT / ".build/release/MeetingReplay", "--pair", pair]
    if source:
        cmd += ["--lock", source]
    subprocess.run(cmd+[ROOT / "Resources/Models.json", models, report, file], check=True)
    trial = json.loads(report.read_text(encoding="utf-8"))["trials"][0]
    rows = trial["final"]
    if trial["blocked"] or trial["orphanDrafts"] or len(rows) != len(expectations):
        raise SystemExit("Unexpected channel proof, drafts or row count")
    for r, (lane, lang, original, translated) in zip(rows, expectations):
        if (r["lang"] != lang or r["lane"] != lane or original not in r["original"].lower()
                or translated not in r["translation"].lower()):
            raise SystemExit(f"Check {pair} lane {lane}: {r['original']} → {r['translation']}")
    print("PASS", pair, source or ("mapped stereo" if "dual" in file.name else "automatic"),
          len(rows), "finals", round(trial["seconds"], 2), "processing seconds", flush=True)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", type=Path, help="folder prepared via Scripts/models.py --pair all")
    args = parser.parse_args()
    models = args.models.resolve()
    with tempfile.TemporaryDirectory(prefix="TinglanPairs-") as td:
        temp = Path(td)
        jp = read("japanese")
        tl = read("tagalog")
        ja, en = jp[:-58744], jp[-58744:]
        write(temp / "en.wav", en)
        write(temp / "ja-dual.wav", ja, en)
        write(temp / "tl-dual.wav", tl, en)
        japanese = [(0, "ja", "会議", "meeting")]
        filipino = [(0, "tl", "salamat", "thank"), (0, "tl", "tanong", "question")]
        for pair, file, expected, word in [
            ("ja-en", "ja", japanese, "金曜"), ("tl-en", "tl", filipino, "biyernes")
        ]:
            if pair == "ja-en":
                check(temp, models, pair, None, FIXTURES / "japanese.wav", expected+[(0, "en", "report", word)])
            else:
                check(temp, models, pair, "tl", FIXTURES / "tagalog.wav", expected)
                check(temp, models, pair, "en", temp / "en.wav", [(0, "en", "report", word)])
            check(temp, models, pair, None, temp / (file+"-dual.wav"), expected+[(1, "en", "report", word)])
    print("PASS both optional directions and simulated channel routing. No physical microphones tested.")
