#!/usr/bin/env python3
"""Check persisted history in a new process using the repository's synthetic speech."""
from pathlib import Path
import argparse
import signal
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
args = argparse.ArgumentParser(description=__doc__)
args.add_argument("models", type=Path, help="verified 13-file Chinese/English directory")
options = args.parse_args()
target = root / ".build/release/MeetingReplay"
if not target.is_file():
    raise SystemExit("Run swift build -c release first")
with tempfile.TemporaryDirectory(prefix="TinglanAudit-") as tmp:
    common = [tmp, root / "Resources/Models.json", options.models.resolve(), root / "Verification/Fixtures"]
    with subprocess.Popen([target, "--history-audit", "write", *common], cwd=root) as child:
        try:
            deadline = time.monotonic() + 150
            while not (Path(tmp) / "complete").is_file():
                if child.poll() is not None:
                    raise SystemExit("Synthetic meeting did not complete")
                if time.monotonic() >= deadline:
                    raise SystemExit("Timed out awaiting protected meeting")
                time.sleep(0.1)
        finally:
            # Only the child created above, only the disposable library.
            if child.poll() is None:
                child.kill()
        if child.wait(timeout=10) != -signal.SIGKILL:
            raise SystemExit("Writer did not terminate as expected")
    print("Writer terminated after both saves. Starting independent verifier.", flush=True)
    subprocess.run([target, "--history-audit", "open", *common], cwd=root, check=True, timeout=90)
