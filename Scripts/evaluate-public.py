#!/usr/bin/env python3
"""Offline evaluation on verified FLEURS dev files only. No data or hypotheses are uploaded."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
# google/fleurs 70bb2e84b976b7e960aa89f1c648e09c59f894dd. CC BY 4.0, see Verification/Beta2.md
DIGEST = {
    "fil": ("c91a86fbc6b62fb914787afb017a827efdea66931e2bc40489bca9257c1f5846",
            "d2ca75380daf5e6844333fc371646b67bafd968d0f905453ffa4b0c4fe0d979a"),
    "ja": ("92beded0999347ad5b8599fe70940e2e7b9232c67c426defb258e596ade94f48",
           "2547f19203e1272aeba99c2235326fea525d6cfb9348bafbea2c3a7929e8e441"),
}

def distance(a, b):
    costs = list(range(len(a) + 1))
    for j, y in enumerate(b, start=1):
        updated = [j]
        for i, x in enumerate(a):
            updated.append(min(updated[-1]+1, costs[i+1]+1, costs[i]+(x != y)))
        costs = updated
    return costs[-1]

def units(text, code):
    if code == "fil":
        return re.findall("[a-z0-9]+", text.lower().replace("'", ""))
    return [c for c in unicodedata.normalize("NFKC", text).lower() if c.isalnum()]

def verify(file, sha):
    h = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024*1024), b""):
            h.update(chunk)
    if h.hexdigest() != sha:
        raise SystemExit("Unexpected dev file digest: " + file.name)

def run(code, dataset, pack, short):
    model = "tl" if code == "fil" else "ja"
    tsv, archive = [dataset / (code+"-dev."+ext) for ext in ("tsv", "tar.gz")]
    verify(tsv, DIGEST[code][0])
    verify(archive, DIGEST[code][1])
    table = [line.split("\t") for line in tsv.read_text(encoding="utf-8").splitlines()]
    references = {row[1]: row[2] for row in table
                  if not short or (5 <= len(row[2].split()) <= 14 and 3 < float(row[5])/16000 <= 6.9)}
    if not references or not all(re.fullmatch(r"\d+\.wav", n) for n in references):
        raise SystemExit("Unexpected source index")
    with tempfile.TemporaryDirectory(prefix="TinglanFleurs-") as tmp:
        temp = Path(tmp)
        # Convert only indexed regular files. Never extract archive paths or links.
        with tarfile.open(archive, "r:gz") as tf:
            for member in tf:
                name = Path(member.name).name
                if not member.isfile() or name not in references:
                    continue
                if not 0 < member.size < 16_000_000:
                    raise SystemExit("Unexpected audio length")
                subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-n", "-f", "wav", "-i", "pipe:0",
                                "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(temp/name)],
                               input=tf.extractfile(member).read(), check=True)
        if {f.name for f in temp.glob("*.wav")} != set(references):
            raise SystemExit("Incomplete source archive")
        print("Running", code, len(references), "samples", flush=True)
        result = temp / "metrics.json"
        subprocess.run([ROOT / ".build/release/MeetingReplay", "--pair", model+"-en", "--lock", model,
                        ROOT / "Resources/Models.json", pack, result, *sorted(temp.glob("*.wav"))],
                       check=True, stdout=subprocess.DEVNULL)
        data = json.loads(result.read_text(encoding="utf-8"))
        rows = data["trials"]
        if len(rows) != len(references) or {r["file"] for r in rows} != set(references):
            raise SystemExit("Missing trials")
        edits = count = empty = translated = 0
        for r in rows:
            ref = units(references[r["file"]], code)
            raw = " ".join(seg["original"] for seg in r["final"])
            edits += distance(ref, units(raw, code))
            count += len(ref)
            empty += not bool(r["final"])
            translated += bool(r["final"]) and all(seg["translation"] for seg in r["final"])
        print(json.dumps(dict(pair=model+"-en", subset="short" if short else "dev", files=len(rows),
                              audio_seconds=round(sum(r["duration"] for r in rows), 3),
                              work_seconds=round(sum(r["seconds"] for r in rows), 3),
                              model_load_seconds=round(data["loadSeconds"], 3),
                              type="WER" if code == "fil" else "CER", edits=edits, reference_units=count,
                              error_rate=round(edits/count, 5), without_final=empty,
                              with_nonempty_translations=translated, blocked=sum(r["blocked"] for r in rows)),
                         ensure_ascii=False, indent=2))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("language", choices=DIGEST)
    parser.add_argument("data", type=Path, help="directory with fil-dev.tsv and fil-dev.tar.gz or ja-dev equivalents")
    parser.add_argument("models", type=Path)
    parser.add_argument("--short", action="store_true", help="short Filipino subset for ASR comparison")
    args = parser.parse_args()
    if args.language != "fil" and args.short:
        parser.error("--short is defined for Filipino only")
    run(args.language, args.data.resolve(), args.models.resolve(), args.short)
