"""Link the in-memory keeper simulator with the pinned VT archive, then supervise its seeds.

  run.py OBJECT --fixed          the named regression seeds in sim/seeds.txt plus seeds 0..199 (zig build test)
  run.py OBJECT --seeds N [--first F]   a long range (zig build sim -- --seeds N)
  run.py OBJECT --seed S [--trace]       one seed; --trace prints every simulated event

Every failure is appended to ~/.tamok-sim/failures.jsonl with the seed, the error, the step, the virtual time and
the commit, marked "-dirty" when tracked keeper files have local changes. A crash (a panic in the keeper or the
simulator) is recorded the same way and the run resumes at the next seed. So is a seed that runs past
--seed-timeout seconds of wall-clock time (default 60): the keeper can stall between simulated polls, where the
simulator's own progress check never runs, so the supervisor kills the child. It never runs in GitHub Actions.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time

KEEPER = Path(__file__).resolve().parents[1]
FIXED_RANGE = (0, 200)
SEED_TIMEOUT = 60.0


def named_seeds():
    seeds = []
    for line in (KEEPER / "sim/seeds.txt").read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            name, seed = line.split()
            seeds.append((name, int(seed)))
    return seeds


def log_failure(record):
    folder = Path.home() / ".tamok-sim"
    folder.mkdir(mode=0o700, exist_ok=True)
    with (folder / "failures.jsonl").open("a") as log:
        print(json.dumps(record), file=log)


def read_lines(stream, lines):
    for line in stream:
        lines.put(line)
    lines.put(None)


def run(binary, first, count, commit, env, max_failures, seed_timeout=SEED_TIMEOUT):
    """Runs [first, first + count), restarting after a crash or a seed that outlives `seed_timeout` seconds.
    Returns the failure records."""
    failures = []
    while count > 0 and len(failures) < max_failures:
        current = None
        timed_out = False
        with subprocess.Popen([binary, str(first), str(count)], stdout=subprocess.PIPE, text=True, env=env) as proc:
            # A reader thread, so the wait for the next line has a deadline: each BEGIN restarts the seed's clock.
            lines = queue.Queue()
            reader = threading.Thread(target=read_lines, args=(proc.stdout, lines), daemon=True)
            reader.start()
            deadline = time.monotonic() + seed_timeout
            while True:
                try:
                    line = lines.get(timeout=max(0.0, deadline - time.monotonic()))
                except queue.Empty:
                    timed_out = True
                    proc.kill()
                    break
                if line is None:
                    break
                kind, *rest = line.split()
                if kind == "BEGIN":
                    current = int(rest[0])
                    deadline = time.monotonic() + seed_timeout
                elif kind == "FAIL":
                    seed, error, step, ms = rest
                    failures.append(dict(seed=int(seed), error=error, step=int(step), virtual_ms=int(ms)))
            status = proc.wait()
            reader.join()
        if current is None:
            if timed_out:
                raise SystemExit(f"simulator started no seed within {seed_timeout:g} s")
            raise SystemExit(f"simulator exited with {status} before starting a seed")
        done = current - first + 1
        if timed_out:
            failures.append(dict(seed=current, error=f"timeout (over {seed_timeout:g} s)", step=None, virtual_ms=None))
        elif status < 0 or (status not in (0, 1)):
            failures.append(dict(seed=current, error=f"crash (status {status})", step=None, virtual_ms=None))
        first, count = current + 1, count - done
    now = datetime.datetime.now(datetime.timezone.utc).isoformat()
    for record in failures:
        log_failure(dict(record, commit=commit, date=now))
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("object", type=Path)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--fixed", action="store_true")
    group.add_argument("--seeds", type=int)
    group.add_argument("--seed", type=int)
    parser.add_argument("--first", type=int, default=0)
    parser.add_argument("--trace", action="store_true")
    parser.add_argument("--max-failures", type=int, default=20)
    parser.add_argument("--seed-timeout", type=float, default=SEED_TIMEOUT, help="wall-clock seconds per seed")
    args = parser.parse_args()
    # A zero limit would skip every seed and still report them as passed.
    if args.max_failures < 1:
        parser.error("--max-failures must be at least 1")
    if not args.seed_timeout > 0:
        parser.error("--seed-timeout must be positive")
    if os.environ.get("GITHUB_ACTIONS") == "true":
        sys.exit("The keeper simulation runs locally only")
    if args.fixed:
        ranges = [(seed, 1) for _, seed in named_seeds()] + [FIXED_RANGE]
    elif args.seeds is not None:
        ranges = [(args.first, args.seeds)]
    else:
        ranges = [(args.seed, 1)]
    if any(n <= 0 or first < 0 or first + n > 2**64 for first, n in ranges):
        parser.error("seed range must be nonempty and fit in u64")
    cache = os.environ.get("TAMOK_KEEPER_TOOLCHAIN", Path.home() / "Library/Caches/tamok/keeper-toolchain")
    vt = Path(os.environ.get("EVIDENCE", cache)) / "ghostty-vt.xcframework/macos-arm64_x86_64"
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=KEEPER, text=True).strip()
    # A run with local changes, such as the injected-bug demo, is logged as "<commit>-dirty".
    if subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=no", "--", "."], cwd=KEEPER,
                               text=True):
        commit += "-dirty"
    env = {k: v for k, v in os.environ.items() if k != "SIM_TRACE"}
    if args.trace:
        env["SIM_TRACE"] = "1"
    with tempfile.TemporaryDirectory(prefix="tamok-sim-") as tmp:
        binary = Path(tmp) / "sim"
        subprocess.run(["clang", "-O2", "-Wall", "-Wextra", "-Werror", "-I", vt / "Headers",
                        KEEPER / "sim/driver.c", KEEPER / "sim/vt.c", KEEPER / "history.c",
                        args.object.resolve(), vt / "libghostty-vt.a", "-lc++", "-o", binary], check=True)
        failures = []
        for first, count in ranges:
            failures += run(binary, first, count, commit, env, args.max_failures - len(failures), args.seed_timeout)
    total = sum(n for _, n in ranges)
    if failures:
        for record in failures:
            print(f"seed {record['seed']}: {record['error']} at step {record['step']}, "
                  f"virtual ms {record['virtual_ms']} (zig build sim -- --seed {record['seed']} --trace)")
        raise SystemExit(f"keeper simulation: {len(failures)} of {total} seeds failed at {commit}; "
                         "logged in ~/.tamok-sim/failures.jsonl")
    print(f"keeper simulation passed {total} seeds at {commit}")


if __name__ == "__main__":
    main()
