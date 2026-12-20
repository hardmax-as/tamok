"""Supervisor tests for sim/run.py against a scripted stand-in for the simulator binary. Nothing is compiled."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

RUN = Path(__file__).resolve().with_name("run.py")
spec = importlib.util.spec_from_file_location("sim_run", RUN)
sim_run = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sim_run)

# Speaks the driver's protocol (sim/driver.c). Seed 1 stalls without printing, as a keeper stuck between simulated
# polls would; seed 2 fails. Each child appends its pid to PIDS, so the test can check that a stalled one is gone.
STAND_IN = """#!/usr/bin/env python3
import os, sys, time
with open(os.environ["PIDS"], "a") as pids:
    print(os.getpid(), file=pids)
first, count = int(sys.argv[1]), int(sys.argv[2])
failed = 0
for seed in range(first, first + count):
    print(f"BEGIN {seed}", flush=True)
    if seed == 1:
        time.sleep(3600)
    if seed == 2:
        failed += 1
        print(f"FAIL {seed} StandInFailure 7 42", flush=True)
print(f"DONE {count} {failed}", flush=True)
sys.exit(1 if failed else 0)
"""


class Supervisor(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="tamok-sim-run-test-"))
        self.binary = self.tmp / "sim"
        self.binary.write_text(STAND_IN)
        self.binary.chmod(0o755)
        self.pids = self.tmp / "pids"
        # Failure records go to $HOME/.tamok-sim; keep them out of the real log.
        patch = mock.patch.dict(os.environ, {"HOME": str(self.tmp)})
        patch.start()
        self.addCleanup(patch.stop)

    def run_range(self, first, count, seed_timeout):
        env = dict(os.environ, PIDS=str(self.pids))
        return sim_run.run(self.binary, first, count, "test", env, max_failures=5, seed_timeout=seed_timeout)

    def test_a_stalled_seed_times_out_and_the_run_continues(self):
        started = time.monotonic()
        failures = self.run_range(0, 4, seed_timeout=0.5)
        self.assertLess(time.monotonic() - started, 30)
        self.assertEqual([(f["seed"], f["error"]) for f in failures],
                         [(1, "timeout (over 0.5 s)"), (2, "StandInFailure")])
        pids = [int(line) for line in self.pids.read_text().split()]
        self.assertEqual(len(pids), 2, "the run restarts once, after the stalled seed")
        with self.assertRaises(ProcessLookupError):
            os.kill(pids[0], 0)
        logged = (self.tmp / ".tamok-sim/failures.jsonl").read_text().splitlines()
        self.assertEqual(len(logged), 2)

    def test_a_healthy_range_passes_within_the_deadline(self):
        self.assertEqual(self.run_range(3, 3, seed_timeout=5), [])

    def test_a_simulator_that_never_starts_a_seed_stops_the_run(self):
        self.binary.write_text("#!/usr/bin/env python3\nimport time\ntime.sleep(3600)\n")
        with self.assertRaises(SystemExit) as stop:
            self.run_range(0, 1, seed_timeout=0.5)
        self.assertIn("started no seed", str(stop.exception))


class Arguments(unittest.TestCase):
    def reject(self, *extra):
        env = {k: v for k, v in os.environ.items() if k != "GITHUB_ACTIONS"}
        result = subprocess.run([sys.executable, RUN, "unused.o", "--seeds", "5", *extra],
                                capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertNotIn("passed", result.stdout)
        return result.stderr

    def test_a_zero_failure_limit_is_rejected_before_any_seed(self):
        self.assertIn("--max-failures must be at least 1", self.reject("--max-failures", "0"))

    def test_a_nonpositive_seed_timeout_is_rejected(self):
        self.assertIn("--seed-timeout must be positive", self.reject("--seed-timeout", "0"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
