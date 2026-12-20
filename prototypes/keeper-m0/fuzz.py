#!/usr/bin/env python3
"""Run the keeper protocol fuzz targets for a wall-clock budget in seconds.

valid-frames and status-reports generate valid input; garbage-frames and garbage-osc send arbitrary
streams into the frame path and the status parsers. A failing garbage input is saved under
testdata/regressions, and `zig build test` replays it."""
import argparse
import os
from pathlib import Path
import re
import signal
import subprocess
import time


def batch(zig, target):
    command = [zig, "build", target, "--fuzz=10000", "-j1", "--summary", "all"]
    with subprocess.Popen(command, cwd=Path(__file__).resolve().parent, start_new_session=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as process:
        try:
            log, _ = process.communicate(timeout=180)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            os.killpg(process.pid, signal.SIGKILL)
            log, _ = process.communicate()
            print(log, flush=True)
            raise
        print(log, end="", flush=True)
        # Zig 0.17.1 can return zero even when its child aborts during fuzzer initialization.
        counts = re.findall(r"^Runs: (\d+) -> (\d+)$", log, re.MULTILINE)
        if process.returncode or re.search(r"^error:", log, re.MULTILINE) or not any(
                int(end) > int(start) for start, end in counts):
            raise SystemExit(f"{target} failed or reported no completed inputs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seconds", type=int)
    args = parser.parse_args()
    if args.seconds < 1:
        parser.error("seconds must be positive")
    directory = os.environ.get("EVIDENCE")
    if not directory or not Path(directory).is_absolute():
        parser.error("set EVIDENCE to the absolute keeper build directory")
    zig = Path(directory) / "zig-aarch64-macos-0.17.1" / "zig"
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        parser.error("Zig 0.17.1 required")
    deadline = time.monotonic() + args.seconds
    while True:
        for target in ("valid-frames", "status-reports", "garbage-frames", "garbage-osc"):
            batch(zig, target)
        if time.monotonic() >= deadline:
            return


if __name__ == "__main__":
    main()
