#!/usr/bin/env python3
"""Score four directions on every aligned tri-lingual FLEURS dev item. Aggregate output only.
Needs Python 3, ffmpeg, sacrebleu 2.5.1, local data, MeetingReplay, and optional text comparison."""
import argparse, json, re, subprocess, tarfile, tempfile, runpy
from pathlib import Path
from sacrebleu.metrics import CHRF

p=argparse.ArgumentParser(description=__doc__)
p.add_argument("source",type=Path)
p.add_argument("data",type=Path)
p.add_argument("models",type=Path)
p.add_argument("--text-tool",type=Path)
args=p.parse_args()
root=args.source.resolve()
dataset=args.data.resolve()
pack=args.models.resolve()
helpers=runpy.run_path(str(root/"Scripts/evaluate-public.py"))
digests={**helpers["DIGEST"],"en":("9d57ee7e91e9d4c92edb39f6bbea668ef8dc2a3ff96eb510d5580b2ad05d17ec",
                                   "2658fda72f199e12676ecac9415094667a4e14e149b146e568ea00b2a2f0954c")}
names={"ja":"ja","tl":"fil","en":"en"}
tables={}
for code,key in names.items():
    tsv=dataset/(key+"-dev.tsv")
    helpers["verify"](tsv,digests[key][0])
    helpers["verify"](dataset/(key+"-dev.tar.gz"),digests[key][1])
    rows=[line.split("\t") for line in tsv.read_text(encoding="utf8").splitlines()]
    # Resolve each parallel sentence ID to the lexicographically first recording.
    tables[code]={r[0]:r for r in sorted(rows,key=lambda item:item[1],reverse=True)}
ids=sorted(set.intersection(*(set(z) for z in tables.values())))
if len(ids)!=135: raise SystemExit("Unexpected parallel intersection")
print("FLEURS common ids",len(ids),flush=True)

def score(output,references):
    metric=CHRF(char_order=6,word_order=0,beta=2,lowercase=True,whitespace=False,eps_smoothing=False)
    value=metric.corpus_score(output,[references])
    return round(value.score,3),str(metric.get_signature())

def extract(code,temp):
    selected={tables[code][i][1] for i in ids}
    target=temp/code
    target.mkdir()
    with tarfile.open(dataset/(names[code]+"-dev.tar.gz"),"r:gz") as tf:
        for m in tf:
            name=Path(m.name).name
            if not m.isfile() or name not in selected: continue
            if not 0<m.size<16_000_000 or not re.fullmatch(r"\d+\.wav",name):raise SystemExit("Invalid file")
            subprocess.run(["ffmpeg","-v","error","-nostdin","-n","-f","wav","-i","pipe:0",
                            "-ar","16000","-ac","1","-c:a","pcm_s16le",str(target/name)],
                           input=tf.extractfile(m).read(),check=True)
    if set(f.name for f in target.glob("*.wav"))!=selected: raise SystemExit("Missing samples")

def references(code):
    return [tables[code][i][2] for i in ids]

def from_audio(a,b,pair,temp):
    files=[temp/a/tables[a][i][1] for i in ids]
    report=temp/(a+"-"+b+".json")
    subprocess.run([root/".build/release/MeetingReplay","--pair",pair,"--lock",a,root/"Resources/Models.json",
                    pack,report,*files],check=True,stdout=subprocess.DEVNULL)
    trials=json.loads(report.read_text(encoding="utf-8"))["trials"]
    if [r["file"] for r in trials]!=[p.name for p in files]:raise SystemExit("Unexpected order")
    rows=[" ".join(s["translation"] for s in r["final"]) for r in trials]
    chrf,sig=score(rows,references(b))
    return dict(source="audio",direction=a+"-"+b,clips=len(rows),audio_s=round(sum(x["duration"] for x in trials),3),
                work_s=round(sum(x["seconds"] for x in trials),3),empty=rows.count(""),segments=sum(len(x["final"]) for x in trials),
                with_all_translations=sum(bool(x["final"]) and all(z["translation"] for z in x["final"]) for x in trials),
                chrf2=chrf,signature=sig)

with tempfile.TemporaryDirectory(prefix="LingoTideFleurs-") as path:
    temporary=Path(path)
    if args.text_tool:
        for other in ("ja","tl"):
            tool=args.text_tool.resolve()
            request=temporary/"request.json"
            result=temporary/"output.json"
            request.write_text(json.dumps([[k,text] for k in [other,"en"] for text in references(k)]))
            subprocess.run([tool,other+"-en",pack,request,result],check=True)
            data=json.loads(result.read_text(encoding="utf-8"))
            if len(data)!=len(ids)*2:raise SystemExit("Unexpected text batch")
            for i,(a,b) in enumerate([(other,"en"),("en",other)]):
                values=data[i*135:(i+1)*135]
                chrf,sig=score([x[0] for x in values],references(b))
                print(json.dumps(dict(source="text",direction=a+"-"+b,items=len(values),
                     truncated=sum(x[1]=="truncated" for x in values),failed=sum(x[1]=="failed" for x in values),
                     chrf2=chrf,signature=sig)),flush=True)
    for code in names:
        extract(code,temporary)
    for a,b,pair in [("en","tl","tl-en"),("en","ja","ja-en"),("tl","en","tl-en"),("ja","en","ja-en")]:
        print("Running synthetic-independent public source",a,b,flush=True)
        print(json.dumps(from_audio(a,b,pair,temporary)),flush=True)
