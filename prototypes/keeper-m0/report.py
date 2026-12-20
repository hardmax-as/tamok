"""Recompute recorded percentiles and memory deltas from a local evidence directory."""
import hashlib
import json
import math
import os
from pathlib import Path

ROOT = Path(os.environ["EVIDENCE"])
BACKENDS = ("swift", "zig", "zmx")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def nearest_rank(values, fractions):
    ordered = sorted(values)
    return [ordered[math.ceil(p * len(values))-1] for p in fractions]


def check_echo(run):
    rows = []
    for backend in BACKENDS:
        behavior, row = [json.loads(line) for line in (run / f"{backend}.jsonl").read_text().splitlines()]
        if not all(behavior[k] for k in ("reattach", "observer_screen", "observer_resize_ignored",
                                         "controller_resize")):
            raise ValueError("failed behavior in " + run.name)
        raw = run / f"{backend}-1000-rtt.json"
        samples = json.loads(raw.read_text())
        if row["mode"] != backend or row["samples"] != 1000 or set(row["p95_p99"]) != {
            "pty_echo_ms", "headless_echo_ms"
        }:
            raise ValueError("unexpected measurement schema")
        for key, expected in row["p95_p99"].items():
            values = samples[key]
            if len(values) != 1000 or not all(math.isfinite(x) and x >= 0 for x in values):
                raise ValueError("invalid samples in " + str(raw))
            if nearest_rank(values, (.95, .99)) != expected:
                raise ValueError("percentile mismatch in " + str(raw))
        if any(p > h for p, h in zip(samples["pty_echo_ms"], samples["headless_echo_ms"])):
            raise ValueError("invalid endpoint order")
        offsets = samples.get("dispatch_offset_ms")
        if offsets:
            gaps = [b - a for a, b in zip(offsets, offsets[1:])]
            row["actual_spacing_ms_p50_p95"] = nearest_rank(gaps, (.50, .95))
        rows.append(dict(row, raw_sha256=digest(raw)))
    overlap = min(row["ended"] for row in rows) - max(row["started"] for row in rows)
    if overlap <= 0:
        raise ValueError("no common measurement window in " + run.name)
    result = dict(run=run.name, overlap_seconds=overlap, rows=rows)
    telemetry = run / "load.jsonl"
    if telemetry.exists():
        points = [json.loads(line) for line in telemetry.read_text().splitlines()]
        load = [p["load_1_5_15"][0] for p in points]
        result["one_minute_load_range"] = [min(load), max(load)]
        result["telemetry_sha256"] = digest(telemetry)
    return result


def check_memory(backend, state):
    path = ROOT / f"{backend}-{state}.jsonl"
    row = json.loads(path.read_text())
    n = row["sessions"]
    delta = (row["viewer"] - row["warm_viewer"] + sum(row["keepers"]) + sum(row["relays"])) / n
    expected = dict(children=n, keepers=0 if backend == "zmx" else n,
                    relays=n if state == "attached" else 0,
                    external_clients=n if backend == "zmx" and state == "attached" else 0,
                    external_servers=n if backend == "zmx" else 0)
    if any(len(row[name]) != count for name, count in expected.items()):
        raise ValueError("incomplete attribution in " + str(path))
    if n != 3 or row["seconds"] != 300 or not math.isclose(row["mean_incremental_bytes"], delta):
        raise ValueError("footprint mismatch in " + str(path))
    return dict(row, sha256=digest(path))


if __name__ == "__main__":
    runs = []
    incomplete = []
    for run in sorted(ROOT.glob("echo.*")):
        if not run.is_dir():
            continue
        status = run / "exit-status"
        if not (run / "complete").is_file() or not status.is_file() or status.read_text().strip() != "0":
            incomplete.append(run.name)
            continue
        if not all((run / f"{backend}-1000-rtt.json").exists() for backend in BACKENDS):
            incomplete.append(run.name)
            continue
        runs.append(check_echo(run))
    if not runs:
        raise ValueError("no completed echo runs")
    runs.sort(key=lambda run: run["rows"][0]["started"])
    memory = [check_memory(b, s) for b in BACKENDS for s in ("detached", "attached")]
    report = dict(echo_runs=runs, incomplete_echo_runs=incomplete, footprint=memory)
    manifest = ROOT / "build-info.txt"
    if manifest.exists():
        report["build"] = manifest.read_text().replace(str(ROOT.resolve()) + "/", "").splitlines()
    print(json.dumps(report, indent=2))
