"""Crash and replace only a disposable shell created by this fixture."""
import base64
import hashlib
import os
import pwd
import shlex
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import unittest

KEEPER = Path(os.environ.get("EVIDENCE", ".")) / "zig-keeper"
ARG = "space ; literal $()"
SCRIPT = """\
if [[ $1 == restored ]]; then
    printf '%s\\n%s' "$2" "$HOME" > restored
else
    "$2" "$3" report "$$" "$0"
    IFS= read -r unexpected_input
    printf '%s' "$unexpected_input" > unexpected_input
fi
"""


def reporter(pid, script):
    token = os.environ["OSC7577_TOKEN"]
    args = ["bash", "--noprofile", "--norc", script, "restored", ARG]
    encoded = [base64.b64encode(value.encode()).decode() for value in args]
    folder = base64.b64encode(os.getcwd().encode()).decode()
    body = f"pid={pid}:time={int(time.time())}:cwd={folder}:argv=" + ",".join(encoded)
    digest = hashlib.sha256((body + ":" + token).encode()).hexdigest()
    raw = (body + ":mac=" + digest).encode()
    os.write(1, b"\x1b]7577;" + raw[:24])
    os.write(1, raw[24:] + b"\x1b\\")
    # Unauthenticated output must never clear the valid record.
    os.write(1, b"\x1b]7577;pid=1:time=1:clear=1:mac=" + b"0" * 64 + b"\x07")


class ResumeTest(unittest.TestCase):
    def test_record_survives_crash_and_argv_reaches_new_pty(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            pane = root / "first"
            new = root / "replacement"
            cwd = root / "fixture folder"
            for directory in (pane, new, cwd):
                directory.mkdir(mode=0o700)
            script = root / "fixture.sh"
            script.write_text(SCRIPT)
            args = ["bash", "--noprofile", "--norc", str(script), "emit", sys.executable, __file__]
            process = subprocess.Popen([str(KEEPER), "--resume", str(cwd), "/bin/bash", *args],
                                       cwd=pane, stdout=subprocess.PIPE, env={})
            try:
                self.assertTrue(select.select([process.stdout], [], [], 5)[0])
                self.assertEqual(process.stdout.read(1), b"\x01")
                record = pane / "resume.v1"
                for _ in range(200):
                    if record.exists():
                        break
                    time.sleep(.025)
                fields = record.read_bytes().decode().split("\0")
                self.assertEqual(record.stat().st_mode & 0o777, 0o600)
                self.assertEqual(fields[1:4], ["/bin/bash", str(cwd), str(pane)])
                self.assertEqual(fields[4:], ["bash", "--noprofile", "--norc", str(script), "restored", ARG, ""])
            finally:
                process.kill()
                process.wait(timeout=5)
                process.stdout.close()
            self.assertTrue(record.is_file())
            metadata = fields[0].split()
            environment = {"TAMOK_KEEPER_RESUME_HOME": str(pane),
                           "TAMOK_KEEPER_RESUME_IDENTITIES": " ".join(metadata[5:9])}
            result = subprocess.run([str(KEEPER), "--resume", fields[2], fields[1], *fields[4:-1]],
                                    cwd=new, env=environment,
                                    capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 0)
            self.assertEqual((cwd / "restored").read_text(), ARG + "\n" + str(pane))
            self.assertFalse((cwd / "unexpected_input").exists())

    def test_resumed_program_runs_with_the_login_path(self):
        # TAM-172: with only /bin:/usr/bin, claude and codex are not found and resume fails.
        if pwd.getpwuid(os.getuid()).pw_shell != "/bin/zsh":
            self.skipTest("the fixture's login PATH comes from a zsh ZDOTDIR")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            pane, cwd, zdotdir, tools = root / "pane", root / "fixture folder", root / "zdotdir", root / "login tools"
            for directory in (pane, cwd, zdotdir, tools):
                directory.mkdir(mode=0o700)
            probe = tools / "tamok-login-probe"
            probe.write_text("#!/bin/sh\nprintf found > \"$1\"\n")
            probe.chmod(0o700)
            (zdotdir / ".zprofile").write_text(f"path=({shlex.quote(str(tools))} $path)\n")
            folder, binary = cwd.stat(), Path("/bin/bash").stat()
            environment = {"TAMOK_KEEPER_RESUME_HOME": str(pane), "ZDOTDIR": str(zdotdir),
                           "PATH": "/nonexistent-tamok-path",
                           "TAMOK_KEEPER_RESUME_IDENTITIES":
                               f"{folder.st_dev} {folder.st_ino} {binary.st_dev} {binary.st_ino}"}
            script = 'tamok-login-probe found; ps -o command= -p $$ > command; printf "%s" "$HOME" > home'
            result = subprocess.run([str(KEEPER), "--resume", str(cwd), "/bin/bash",
                                     "bash", "--noprofile", "--norc", "-c", script],
                                    cwd=pane, env=environment, capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 0, result)
            self.assertEqual((cwd / "found").read_text(), "found")
            # The login shell replaced itself: the recorded argv[0] and the recorded HOME remain.
            self.assertTrue((cwd / "command").read_text().startswith("bash --noprofile --norc -c"))
            self.assertEqual((cwd / "home").read_text(), str(pane))

    def test_allocator_settings_of_the_keeper_do_not_reach_the_program(self):
        # The host starts a keeper with allocator settings (TAM-145). They are for the keeper alone.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            pane, cwd = root / "pane", root / "fixture folder"
            for directory in (pane, cwd):
                directory.mkdir(mode=0o700)
            folder, binary = cwd.stat(), Path("/bin/bash").stat()
            environment = {"TAMOK_KEEPER_RESUME_HOME": str(pane), "LANG": "C",
                           "MallocMaxMagazines": "1", "MallocSpaceEfficient": "1",
                           "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0",
                           "TAMOK_KEEPER_RESUME_IDENTITIES":
                               f"{folder.st_dev} {folder.st_ino} {binary.st_dev} {binary.st_ino}"}
            result = subprocess.run([str(KEEPER), "--resume", str(cwd), "/bin/bash",
                                     "bash", "--noprofile", "--norc", "-c", "env > environment"],
                                    cwd=pane, env=environment, capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 0, result)
            names = {line.partition("=")[0] for line in (cwd / "environment").read_text().splitlines()}
            self.assertIn("LANG", names)
            self.assertEqual([name for name in names if name.startswith(("Malloc", "LIBDISPATCH"))], [])


if __name__ == "__main__":
    if sys.argv[1:2] == ["report"]:
        reporter(*sys.argv[2:])
    else:
        unittest.main()
