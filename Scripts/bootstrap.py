#!/usr/bin/env python3
"""Fetch the pinned C++ runtime for development. Does not fetch speech models."""
import argparse, hashlib, io, os, pathlib, platform, shutil, subprocess, sys, tempfile, zipfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
VERSION = "1.23.2"
BASE = f"https://github.com/microsoft/onnxruntime/releases/download/v{VERSION}/onnxruntime-"
IOS = (f"https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/{VERSION}/microsoft.ml.onnxruntime.{VERSION}.nupkg",
       "25fe172f7fcdf34f2b5b02c8b997f6b88abc282956849d4af4335af23d0c4e4a")
HOSTS = {"Darwin": (BASE + f"osx-universal2-{VERSION}.tgz","49ae8e3a66ccb18d98ad3fe7f5906b6d7887df8a5edd40f49eb2b14e20885809"),
         "Linux": (BASE + f"linux-x64-{VERSION}.tgz","1fa4dcaef22f6f7d5cd81b28c2800414350c10116f5fdd46a2160082551c5f9b")}

def setup(kind, archive):
    if kind == "host" and platform.system()=="Linux" and platform.machine()!="x86_64":
        sys.exit("The Linux test bundle is for x86_64")
    dest = ROOT / "Vendor" / ("iOS" if kind == "ios" else "Host")
    dest.parent.mkdir(parents=True,exist_ok=True)
    url,digest = IOS if kind=="ios" else HOSTS[platform.system()]
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        if not archive:
            archive = pathlib.Path(tmp)/"download"
            subprocess.run(["curl","--proto","=https","--proto-redir","=https","-fsSL","--retry","3",url,"-o",str(archive)],check=True)
        if hashlib.sha256(archive.read_bytes()).hexdigest()!=digest: sys.exit("Runtime SHA-256 mismatch")
        stage = pathlib.Path(tmp)/"stage"
        stage.mkdir()
        if kind == "ios":
            with zipfile.ZipFile(archive) as payload:
                packed = payload.read("runtimes/ios/native/onnxruntime.xcframework.zip")
            if hashlib.sha256(packed).hexdigest()!="60cd467b88cbe61142dd3f9f6c1e5f4e1d88e3c48a943335aea7587324d48bb6":
                sys.exit("XCFramework SHA-256 mismatch")
            with zipfile.ZipFile(io.BytesIO(packed)) as x:
                for name in x.namelist():
                    if name.startswith("onnxruntime.xcframework/") and "maccatalyst/" not in name:
                        x.extract(name,stage)
            # Only iOS slices are needed. Make the plist agree with the shipped files.
            import plistlib
            f=stage/"onnxruntime.xcframework"/"Info.plist"
            cfg=plistlib.loads(f.read_bytes())
            cfg["AvailableLibraries"]=[x for x in cfg["AvailableLibraries"] if x.get("SupportedPlatformVariant")!="maccatalyst"]
            f.write_bytes(plistlib.dumps(cfg))
        else:
            subprocess.run(["tar","-xzf",str(archive),"-C",str(stage),"--strip-components=1"],check=True)
        (stage/"Tinglan-runtime.sha256").write_text(digest+"  "+url+"\n")
        if dest.exists():
            if not (dest/"Tinglan-runtime.sha256").is_file():
                sys.exit("Will not replace unmanaged directory "+str(dest))
            os.rename(dest,pathlib.Path(tmp)/"old")
        os.rename(stage,dest)
    print(kind,VERSION,digest,"OK")

if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("kind",choices=["ios","host"])
    parser.add_argument("--archive",type=pathlib.Path)
    arg=parser.parse_args()
    setup(arg.kind,arg.archive)
