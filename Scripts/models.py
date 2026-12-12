#!/usr/bin/env python3
"""Optional desktop preparation. The phone accepts only the pinned files."""
import argparse, hashlib, json, os, subprocess, sys, tempfile
from pathlib import Path
catalog=json.loads((Path(__file__).resolve().parents[1]/"Resources/Models.json").read_text())
p=argparse.ArgumentParser()
p.add_argument("directory",type=Path)
p.add_argument("--verify",action="store_true",help="never open a network connection")
p.add_argument("--pair",choices=["zh-en","ja-en","tl-en","all"],default="zh-en",
               help="fetch only this pair, or the union for full simulator validation")
opt=p.parse_args()
rows=catalog["assets"].copy()
if opt.pair == "all":
    for extra in catalog["additional"].values(): rows.extend(extra)
elif opt.pair != "zh-en":
    rows=[r for r in rows if r["role"] in {"asr","speaker","turn","vad"}]+catalog["additional"][opt.pair]
if len({r["file"] for r in rows})!=len(rows):sys.exit("Duplicate model name")
if not opt.verify: opt.directory.mkdir(parents=True,exist_ok=True)
def valid(path,a):
    if not path.is_file() or path.is_symlink() or path.stat().st_size!=a["size"]: return False
    sha=hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda:f.read(1024*1024),b""):sha.update(chunk)
    return sha.hexdigest()==a["sha256"]
errors=[]
for asset in rows:
    file=opt.directory/asset["file"]
    if not valid(file,asset) and not opt.verify:
        if file.exists() or file.is_symlink(): sys.exit(f"Existing file differs. Move it aside before retrying: {file}")
        with tempfile.TemporaryDirectory(dir=opt.directory) as tmp:
            staging=Path(tmp)/"incoming"
            subprocess.run(["curl","--proto","=https","--proto-redir","=https","-fL","--retry","3",asset["url"],"-o",str(staging)],check=True)
            if not valid(staging,asset): sys.exit("Failed verification "+str(file))
            os.rename(staging,file)
    if not valid(file,asset):
        print("MISSING OR INVALID",file.name)
        errors.append(file)
    else: print("OK",asset["file"],asset["size"],asset["sha256"])
if errors: sys.exit(2)
print("Pack",opt.pair,catalog["version"],len(rows),"files",sum(a["size"] for a in rows),"bytes")
