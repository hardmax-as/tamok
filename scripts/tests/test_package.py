"""Exercise the process watchdog without starting a compiler or waiting for a real suite deadline."""
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch


watchdog = runpy.run_path(str(Path(__file__).resolve().parents[1] / "test-package"))
run_package = watchdog["run"]
stop_group = watchdog["stop_group"]


class DeadlineTests(unittest.TestCase):
    def run_fixture(self, source):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "swift"
            executable.write_text("#!/usr/bin/python3 -I\nimport sys, time\n" + source)
            executable.chmod(0o755)
            with patch.dict(os.environ, PATH=directory):
                return run_package([], idle_seconds=0.1)

    def test_build_time_is_outside_the_test_deadline(self):
        self.assertEqual(self.run_fixture("time.sleep(1.2)\nsys.exit(7)"), 7)

    def test_hung_test_exits_even_if_it_ignores_cancellation(self):
        with tempfile.TemporaryDirectory() as scratch:
            helper_pid = Path(scratch) / "pid"
            source = (
                "import subprocess\n"
                "helper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'], start_new_session=True)\n"
                f"with open({str(helper_pid)!r}, 'w') as out: out.write(str(helper.pid))\n"
                "events = sys.argv[sys.argv.index('--event-stream-output-path') + 1]\n"
                "with open(events, 'w') as out:\n"
                "    out.write('{\"kind\":\"event\",\"payload\":{\"kind\":\"testStarted\"}}\\n')\n"
                "helper.wait()\n"
            )
            self.assertEqual(self.run_fixture(source), 124)
            pid = int(helper_pid.read_text())
            self.assert_process_exited(pid)

    def assert_process_exited(self, pid):
        for _ in range(20):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        self.fail(f"The timed-out test helper {pid} outlived its SwiftPM parent")

    def spawn(self, source):
        child = subprocess.Popen([sys.executable, "-I", "-c", source], stdout=subprocess.PIPE,
                                 text=True, start_new_session=True)

        def cleanup():
            if child.poll() is None:
                child.kill()
            child.wait()
            child.stdout.close()

        self.addCleanup(cleanup)
        return child

    def test_normal_term_exit_does_not_escalate(self):
        child = self.spawn("import time; print('ready', flush=True); time.sleep(10)")
        self.assertEqual(child.stdout.readline().strip(), "ready")
        with patch.object(os, "killpg", wraps=os.killpg) as signal_group:
            stop_group(child, grace_seconds=0.5)
        self.assertEqual(child.returncode, -signal.SIGTERM)
        signal_group.assert_called_once_with(child.pid, signal.SIGTERM)

    def test_surviving_helpers_are_stopped_without_signalling_a_sibling(self):
        sibling = self.spawn("import time; print('ready', flush=True); time.sleep(10)")
        self.assertEqual(sibling.stdout.readline().strip(), "ready")
        code = (
            "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
            "print('ready', flush=True); time.sleep(10)"
        )
        child = self.spawn(
            "import subprocess, sys, time\n"
            f"code = {code!r}\n"
            "for separate in (False, True):\n"
            "    helper = subprocess.Popen([sys.executable, '-I', '-c', code], "
            "stdout=subprocess.PIPE, text=True, start_new_session=separate)\n"
            "    assert helper.stdout.readline().strip() == 'ready'\n"
            "    print(helper.pid, flush=True)\n"
            "time.sleep(10)"
        )
        helper, separate = (int(child.stdout.readline()) for _ in range(2))
        with patch.object(os, "killpg", wraps=os.killpg) as signal_group:
            stop_group(child, grace_seconds=0.5)
        self.assertEqual(child.returncode, -signal.SIGTERM)
        self.assert_process_exited(helper)
        self.assert_process_exited(separate)
        self.assertIsNone(sibling.poll())
        self.assertEqual({call.args[0] for call in signal_group.call_args_list}, {child.pid, separate})
        self.assertIn(((child.pid, signal.SIGKILL), {}), signal_group.call_args_list)
        self.assertIn(((separate, signal.SIGKILL), {}), signal_group.call_args_list)

    def test_recycled_group_is_not_signalled_after_grace(self):
        child = Mock(pid=100)
        initial = {
            100: (1, 100, "S", "old"),
            200: (100, 200, "S", "old"),
            201: (200, 200, "S", "old"),
        }
        after_term = {
            # The original group 100 exited; an unrelated job reused its leader's PID.
            100: (1, 100, "S", "new"),
            # Group 200's leader exited, but its original child is still running.
            201: (1, 200, "S", "old"),
        }
        with patch.dict(stop_group.__globals__, {
            "process_rows": Mock(side_effect=[initial, initial, after_term, after_term, after_term]),
        }), patch.object(os, "killpg") as signal_group:
            stop_group(child, grace_seconds=0)
        self.assertEqual(
            {call.args for call in signal_group.call_args_list},
            {(100, signal.SIGTERM), (200, signal.SIGTERM), (200, signal.SIGKILL)},
        )


if __name__ == "__main__":
    unittest.main()
