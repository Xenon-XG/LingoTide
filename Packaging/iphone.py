#!/usr/bin/env python3
"""Package a Release-iphoneos build or check the downloaded unsigned IPA.

On a Mac, from the repository root (no Apple credentials or models required):
  python3 Scripts/bootstrap.py ios && shasum -a 256 -c RUNTIME.sha256
  python3 Packaging/iphone.py build /tmp/LingoTide-output

Check an IPA on any host with Python 3.9+ and this source revision:
  python3 Packaging/iphone.py verify /path/to/LingoTide.ipa
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import stat
import struct
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Resources"
VERSION = "1.0.0"
BUILD = "2"
NAME = f"LingoTide-{VERSION}-{BUILD}-iphoneos-arm64-unsigned.ipa"
BUNDLE = "Payload/Tinglan.app/"
LICENSES = {"Licenses/" + name + ".txt" for name in (
    "Apache-2.0", "CC-BY-4.0", "CC-BY-SA-4.0", "FunASR", "ONNXRuntime",
    "ORT-Notices", "Silero", "Sources", "pyannote")}
REQUIRED = LICENSES | {"Tinglan", "Info.plist", "PrivacyInfo.xcprivacy", "Assets.car", "Models.json"}
DIRS = {"Payload/", BUNDLE, BUNDLE + "Licenses/"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_binary(data):
    # A simulator executable can also be arm64. Check LC_BUILD_VERSION, not just the CPU.
    magic, cpu, subtype, kind, count, total, _, _ = struct.unpack_from("<8I", data)
    require((magic, cpu, subtype, kind) == (0xfeedfacf, 0x0100000c, 0, 2),
            "Expected a thin arm64 Mach-O executable")
    end = 32 + total
    require(0 < count < 4096 and end <= len(data), "Bad Mach-O header")
    pos, platforms = 32, []
    for _ in range(count):
        command, size = struct.unpack_from("<II", data, pos)
        require(size >= 8 and size % 8 == 0 and pos + size <= end, "Bad Mach-O load command")
        require(command != 0x1d, "Unexpected LC_CODE_SIGNATURE")
        if command == 0x32:
            require(size >= 24, "Truncated build version")
            platforms.append(struct.unpack_from("<III", data, pos + 8))
        pos += size
    require(pos == end and len(platforms) == 1, "Missing or ambiguous platform")
    platform, minimum, sdk = platforms[0]
    require(platform == 2 and minimum == 17 << 16, "Expected iOS device, minimum 17.0")
    require(sdk >= minimum, "Bad device SDK")
    for marker in (b"-TinglanUITest", b"-TinglanModelUITest", b"TinglanEvidence/room.wav",
                   b"-SyntheticLongMeeting", b"-HistoryNonce", b"-CorruptTestRecording", b"-TwoSyntheticInputs",
                   b"-JapaneseRoom", b"-TagalogRoom", b"/iPhoneSimulator.platform/", b"libXCTest", b"/XCTest.framework/"):
        require(marker not in data, "Debug, test or simulator code in binary")
    return f"{sdk >> 16}.{(sdk >> 8) & 255}"


def check_metadata(files, sdk):
    info = plistlib.loads(files["Info.plist"])
    expected = {
        "CFBundlePackageType": "APPL", "CFBundleIdentifier": "local.tinglan.meeting",
        "CFBundleDisplayName": "听澜", "CFBundleExecutable": "Tinglan",
        "CFBundleShortVersionString": VERSION, "CFBundleVersion": BUILD,
        "MinimumOSVersion": "17.0", "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "DTPlatformName": "iphoneos", "UIDeviceFamily": [1], "LSRequiresIPhoneOS": True,
    }
    for key, value in expected.items():
        require(info.get(key) == value, "Unexpected Info.plist field " + key)
    require(info.get("DTSDKName", "").startswith("iphoneos" + sdk), "SDK mismatch")
    require(info.get("NSMicrophoneUsageDescription"), "No microphone usage description")
    require(not any("simulator" in str(v).lower() for v in info.values()), "Simulator metadata")
    require(plistlib.loads(files["PrivacyInfo.xcprivacy"]) ==
            plistlib.loads((RESOURCES / "PrivacyInfo.xcprivacy").read_bytes()), "Privacy manifest changed")
    for member in LICENSES | {"Models.json"}:
        require(files[member] == (RESOURCES / member).read_bytes(), "Resource mismatch: " + member)
    catalog = json.loads(files["Models.json"])
    sizes = [asset["size"] for asset in catalog["assets"]]
    require(len(sizes) == 13 and sum(sizes) == 505793567, "Unexpected model catalog")
    extras = {code: (len(rows), sum(r["size"] for r in rows)) for code, rows in catalog["additional"].items()}
    require(extras == {"ja-en": (8, 257328884), "tl-en": (10, 389451466)}, "Unexpected optional pack")
    if "PkgInfo" in files:
        require(files["PkgInfo"] == b"APPL????", "Unexpected PkgInfo")
    require(files["Assets.car"].startswith(b"BOMStore"), "Invalid compiled assets")
    return info


def verify(path):
    require(0 < path.stat().st_size < 100 * 1024**2, "Unexpected IPA size")
    files = {}
    with ZipFile(path) as archive:
        entries = archive.infolist()
        require(not archive.comment and len(entries) <= 40 and
                sum(e.file_size for e in entries) < 128 * 1024**2, "Unexpected ZIP layout")
        require(len({e.filename.casefold() for e in entries}) == len(entries), "Duplicate entry")
        for e in entries:
            mode = e.external_attr >> 16
            require(e.orig_filename == e.filename and not (e.flag_bits & 1) and
                    not e.comment and not e.extra, "Unexpected ZIP metadata")
            if e.is_dir():
                require(e.filename in DIRS and stat.S_ISDIR(mode) and e.file_size == 0, "Unexpected folder")
                continue
            require(e.filename.startswith(BUNDLE) and stat.S_ISREG(mode), "Expected app files only")
            name = e.filename[len(BUNDLE):]
            # Reject weights, recordings, profiles, signatures, private data, tests and extra binaries.
            icon = re.fullmatch(r"AppIcon[0-9]+x[0-9]+@[23]x(?:~iphone)?\.png", name)
            # actool can also generate this compatibility icon from the universal iOS source.
            # UIDeviceFamily and the Mach-O platform are checked independently of icon names.
            compat_icon = name == "AppIcon76x76@2x~ipad.png"
            require(name in REQUIRED or name == "PkgInfo" or icon or compat_icon,
                    "Unexpected app resource: " + name)
            require(stat.S_IMODE(mode) == (0o755 if name == "Tinglan" else 0o644), "Bad permissions")
            data = archive.read(e)  # Verifies CRC before accepting the member.
            require(data, "Empty app resource")
            if icon or compat_icon:
                require(data.startswith(b"\x89PNG\r\n\x1a\n"), "Invalid PNG icon")
            if compat_icon:
                header = data.find(b"IHDR", 8, 64)  # Optimised PNGs may have a CgBI chunk first.
                require(header >= 12 and struct.unpack_from(">II", data, header + 4) == (152, 152),
                        "Unexpected compatibility icon dimensions")
            require(not re.search(rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|"
                                  rb"github_pat_[A-Za-z0-9_]{50,}|gh[pousr]_[A-Za-z0-9]{36}", data),
                    "Possible credential in bundle")
            files[name] = data
    require(REQUIRED <= files.keys(), "Missing required app resources: " + str(REQUIRED - files.keys()))
    for flag in (b"-TinglanUITest", b"-TinglanModelUITest", b"-CorruptTestRecording", b"-SyntheticLongMeeting"):
        require(flag not in files["Tinglan"], "Test code present in Release")
    sdk = check_binary(files["Tinglan"])
    info = check_metadata(files, sdk)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    print(json.dumps(dict(file=path.name, bytes=path.stat().st_size, sha256=digest,
                          identifier=info["CFBundleIdentifier"], version=VERSION, build=BUILD,
                          target="iphoneos arm64", minimum="17.0", sdk=sdk, signed=False,
                          files=sorted(files), modelsBundled=False), ensure_ascii=False, indent=2))
    return digest


def package(app, folder):
    require(app.is_dir() and not app.is_symlink(), "No Release app")
    folder.mkdir(parents=True, exist_ok=True)
    result = folder / NAME
    checksum = result.with_suffix(".ipa.sha256")
    require(not result.exists() and not checksum.exists(), "Choose an empty output folder")
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        candidate = Path(tmp) / NAME
        with ZipFile(candidate, "x") as archive:
            # Stable order, timestamps and Unix permissions. Never include xattrs or build logs.
            for name in sorted(DIRS):
                entry = ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = ((stat.S_IFDIR | 0o755) << 16) | 0x10
                archive.writestr(entry, b"")
            for item in sorted(app.rglob("*")):
                require(not item.is_symlink(), "Unexpected symlink")
                relative = item.relative_to(app).as_posix()
                if item.is_dir():
                    require(relative == "Licenses", "Unexpected folder: " + relative)
                    continue
                require(item.is_file(), "Unexpected special file")
                entry = ZipInfo(BUNDLE + relative)
                entry.create_system = 3
                perms = 0o755 if relative == "Tinglan" else 0o644
                entry.external_attr = (stat.S_IFREG | perms) << 16
                archive.writestr(entry, item.read_bytes(), ZIP_DEFLATED, compresslevel=9)
        digest = verify(candidate)
        candidate.rename(result)
    checksum.write_text(f"{digest}  {NAME}\n", encoding="ascii")


def build(folder):
    subprocess.run(["shasum", "-a", "256", "-c", "RUNTIME.sha256"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory() as derived:
        subprocess.run([
            "xcodebuild", "-quiet", "-project", "Tinglan.xcodeproj", "-scheme", "Tinglan",
            "-disableAutomaticPackageResolution", "-configuration", "Release", "-sdk", "iphoneos",
            "-destination", "generic/platform=iOS", "-derivedDataPath", derived,
            "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO", "CODE_SIGNING_ALLOWED=NO",
            "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=", "DEVELOPMENT_TEAM=", "build"
        ], cwd=ROOT, check=True)
        app = Path(derived) / "Build/Products/Release-iphoneos/Tinglan.app"
        binary = str(app / "Tinglan")
        for command in (["xcrun", "lipo", "-archs", binary], ["xcrun", "vtool", "-show-build", binary]):
            subprocess.run(command, check=True)
        display = subprocess.run(["/usr/bin/codesign", "--display", str(app)], capture_output=True)
        require(display.returncode != 0 and b"not signed at all" in display.stderr,
                "Could not establish unsigned state with codesign")
        package(app, folder)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("build", "verify"))
    parser.add_argument("path", type=Path, help="output directory for build, or IPA file for verify")
    args = parser.parse_args()
    (build if args.operation == "build" else verify)(args.path.resolve())
