"""Exercise the opt-in Zig shell through its private socket. All input is fixed here."""
from contextlib import closing
import hashlib
import os
import pwd
from pathlib import Path
import select
import signal
import socket
import subprocess
import tempfile
import time
import unittest

import ctypes

from compare import lib, verify_executable

KEEPER = Path(os.environ["EVIDENCE"]).resolve() / "zig-keeper"


def frame(op, x=0, y=0):
    return bytes((1, ord(op), x, y))


def wide_attach(cols=120, rows=40):
    return bytes((1, ord("N"), 0, 0, cols >> 8, cols & 0xff, rows >> 8, rows & 0xff))


def wide_resize(cols, rows):
    return bytes((1, ord("Q"), 0, 0, cols >> 8, cols & 0xff, rows >> 8, rows & 0xff))


class Terminal:
    """A viewer's own terminal, which can have another size than the session."""

    def __init__(self, cols, rows):
        self.screen = lib.screen_new(cols, rows)

    def resize(self, cols, rows):
        lib.screen_resize(self.screen, cols, rows)

    def write(self, data):
        lib.screen_write(self.screen, data, len(data))

    def state(self):
        """The rows without trailing blanks, and the cursor."""
        text = ctypes.create_string_buffer(65536)
        n = lib.screen_text(self.screen, text, len(text))
        assert n >= 0
        rows = [row.rstrip() for row in text.raw[:n].decode().split("\n")]
        while rows and not rows[-1]:
            rows.pop()
        return rows, lib.screen_cursor(self.screen)

    def close(self):
        lib.screen_free(self.screen)


def type_bytes(sock, data):
    sock.sendall(b"".join(frame("I", byte) for byte in data))


def receive(sock, marker=None):
    """With no marker, require EOF as a barrier after a half-close or rejection."""
    data = bytearray()
    deadline = time.monotonic() + 8
    while len(data) < 65536 and time.monotonic() < deadline:
        chunk = sock.recv(8192)
        if not chunk:
            if marker is None:
                return bytes(data)
            raise EOFError("shell closed before checkpoint")
        data.extend(chunk)
        if marker is not None and marker in data:
            return bytes(data)
    raise AssertionError("shell checkpoint exceeded its bound")


def stop_process(process):
    if process.poll() is None:
        process.terminate()
    process.wait(timeout=5)


class ShellFixture(unittest.TestCase):
    binary = KEEPER
    mode = "--shell"

    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir="/tmp", prefix="tm68-shell-")
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name)
        self.endpoint = self.path / "keeper.v1"

    def start(self, history_root=None, *, size_control=False):
        env = {"TAMOK_TEST_SENTINEL": "parent-only", "HOME": "/dev/null"}
        if history_root is not None:
            env["TAMOK_KEEPER_HISTORY_ROOT"] = str(history_root)
        args = [self.binary, self.mode]
        if size_control:
            args.append("--size-control")
        keeper = subprocess.Popen(args, cwd=self.path, env=env)

        self.addCleanup(stop_process, keeper)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            self.assertIsNone(keeper.poll())
            with socket.socket(socket.AF_UNIX) as probe:
                try:
                    probe.connect(str(self.endpoint))
                    return keeper
                except (FileNotFoundError, ConnectionRefusedError):
                    time.sleep(.01)
        self.fail("keeper did not listen")

    def attach(self, request):
        sock = socket.socket(socket.AF_UNIX)
        self.addCleanup(sock.close)
        sock.settimeout(8)
        sock.connect(str(self.endpoint))
        sock.sendall(request)
        return sock

    def controller_connection(self, request):
        return self.attach(request)

    def hang_up(self, connection):
        connection.close()


class Shell(ShellFixture):
    def test_launch_requires_exact_arguments_and_private_directory(self):
        self.assertEqual(subprocess.run([self.binary, self.mode, "extra"], cwd=self.path, timeout=5).returncode, 2)
        self.path.chmod(0o755)
        self.assertEqual(subprocess.run([self.binary, self.mode], cwd=self.path, timeout=5).returncode, 1)
        self.assertFalse(self.endpoint.exists())
        self.path.chmod(0o700)
        self.endpoint.write_bytes(b"occupied")
        self.assertEqual(subprocess.run([self.binary, self.mode], cwd=self.path, timeout=5).returncode, 1)
        self.assertEqual(self.endpoint.read_bytes(), b"occupied")

    def test_managed_zsh_starts_in_the_selected_directory(self):
        directory = self.path / "selected checkout"
        directory.mkdir()
        session = self.path / ("s-" + "a" * 24)
        session.mkdir(mode=0o700)
        keeper = subprocess.Popen([self.binary, "--managed-shell", "/bin/zsh", str(directory)],
                                  cwd=session, env={}, stdout=subprocess.PIPE)
        self.addCleanup(stop_process, keeper)
        self.addCleanup(keeper.stdout.close)
        self.assertTrue(select.select([keeper.stdout], [], [], 8)[0])
        self.assertEqual(keeper.stdout.read(1), b"\x01")
        children = subprocess.check_output(["/usr/bin/pgrep", "-P", str(keeper.pid)], timeout=8).split()
        self.assertEqual(len(children), 1)
        shell = int(children[0])
        verify_executable(shell, "/bin/zsh")
        self.assertEqual(lib.cwd_matches(shell, os.fsencode(directory)), 1)
        os.kill(shell, signal.SIGHUP)
        keeper.wait(timeout=8)
        self.assertFalse(session.exists())

    # TAM-172: a host-started shell is the user's login shell with a clean environment.
    def start_managed(self, shell_path, env):
        directory = self.path / "selected checkout"
        directory.mkdir(exist_ok=True)
        session = Path(tempfile.mkdtemp(dir=self.path, prefix="s-"))
        session.chmod(0o700)
        keeper = subprocess.Popen([self.binary, "--managed-shell", shell_path, str(directory)],
                                  cwd=session, env=env, stdout=subprocess.PIPE)
        self.addCleanup(stop_process, keeper)
        self.addCleanup(keeper.stdout.close)
        self.assertTrue(select.select([keeper.stdout], [], [], 8)[0])
        self.assertEqual(keeper.stdout.read(1), b"\x01")
        children = subprocess.check_output(["/usr/bin/pgrep", "-P", str(keeper.pid)], timeout=8).split()
        self.assertEqual(len(children), 1, "the shell is the keeper's only child, with no login(1) between")
        self.session = session
        return keeper, int(children[0]), directory

    def wait_for(self, path):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if path.exists() and path.stat().st_size:
                return path.read_text()
            time.sleep(.05)
        self.fail(f"{path.name} was never written")

    def test_managed_zsh_is_a_login_shell_with_the_login_path_and_rc_files(self):
        user = pwd.getpwuid(os.getuid())
        rc = self.path / "zdotdir"
        rc.mkdir()
        (rc / ".zprofile").write_text('print -r -- "$PATH" > "$ZDOTDIR/profile-path"\n')
        (rc / ".zshrc").write_text('[[ -o login ]] && print login > "$ZDOTDIR/rc-login"\n'
                                   'print -r -- "$PWD" > "$ZDOTDIR/rc-pwd"\n'
                                   '/usr/bin/env > "$ZDOTDIR/rc-env"\n')
        keeper, child, directory = self.start_managed(
            "/bin/zsh", {"ZDOTDIR": str(rc), "PATH": "/nonexistent-tamok-path", "HOME": "/dev/null"})
        verify_executable(child, "/bin/zsh")
        self.assertEqual(self.wait_for(rc / "rc-login"), "login\n")
        self.assertEqual(Path(self.wait_for(rc / "rc-pwd").strip()).resolve(), directory.resolve())
        login_path = self.wait_for(rc / "profile-path").strip().split(":")
        system = subprocess.check_output(["/usr/libexec/path_helper", "-s"], env={"PATH": ""}, text=True)
        expected = system.split('"')[1].split(":")
        self.assertTrue(set(expected) <= set(login_path), f"{expected} not all in {login_path}")
        self.assertNotIn("/nonexistent-tamok-path", login_path)
        env = dict(line.split("=", 1) for line in self.wait_for(rc / "rc-env").splitlines() if "=" in line)
        self.assertEqual(env["HOME"], user.pw_dir)
        self.assertEqual(env["USER"], user.pw_name)
        self.assertEqual(env["LOGNAME"], user.pw_name)
        self.assertEqual(env["SHELL"], "/bin/zsh")
        self.assertEqual(env["TERM"], "xterm-256color")
        self.assertTrue(env["TMPDIR"].startswith("/"))
        # The resume contract from TAM-142: hooks compare HOME with the pane's initial HOME.
        self.assertEqual(env["TAMOK_KEEPER_INITIAL_HOME"], user.pw_dir)
        self.assertEqual(Path(env["TAMOK_KEEPER_PANE"]).resolve(), self.session.resolve())
        self.assertEqual(len(env["OSC7577_TOKEN"]), 32)
        os.kill(child, signal.SIGHUP)
        keeper.wait(timeout=8)

    def test_managed_shell_environment_excludes_the_keepers_own(self):
        rc = self.path / "zdotdir"
        rc.mkdir()
        (rc / ".zshrc").write_text('/usr/bin/env > "$ZDOTDIR/rc-env"\n')
        inherited = {"ZDOTDIR": str(rc), "LANG": "nb_NO.UTF-8", "LC_CTYPE": "nb_NO.UTF-8",
                     "TAMOK_WORKTREE_PATH": "/tmp/worktree-a", "TAMOK_ROOT_PATH": "/tmp/repo-root",
                     "TAMOK_TEST_SENTINEL": "parent-only", "TAMOK_KEEPER_HISTORY_BYTES": "65536",
                     "ZMX_SESSION": "supa-leak", "XPC_SERVICE_NAME": "com.hardmax.tamok-host",
                     "SSH_AUTH_SOCK": "/tmp/leak", "HOME": "/dev/null", "SHELL": "/bin/false"}
        keeper, child, _ = self.start_managed("/bin/zsh", inherited)
        env = dict(line.split("=", 1) for line in self.wait_for(rc / "rc-env").splitlines() if "=" in line)
        for name in ("TAMOK_TEST_SENTINEL", "TAMOK_KEEPER_HISTORY_BYTES", "ZMX_SESSION", "XPC_SERVICE_NAME",
                     "SSH_AUTH_SOCK"):
            self.assertNotIn(name, env)
        self.assertEqual(env["SHELL"], "/bin/zsh")
        self.assertNotEqual(env["HOME"], "/dev/null")
        # Locale, ZDOTDIR and Tamok worktree path variables pass through.
        self.assertEqual(env["LANG"], "nb_NO.UTF-8")
        self.assertEqual(env["LC_CTYPE"], "nb_NO.UTF-8")
        self.assertEqual(env["ZDOTDIR"], str(rc))
        self.assertEqual(env["TAMOK_WORKTREE_PATH"], "/tmp/worktree-a")
        self.assertEqual(env["TAMOK_ROOT_PATH"], "/tmp/repo-root")
        os.kill(child, signal.SIGHUP)
        keeper.wait(timeout=8)

    def test_managed_bash_is_a_login_shell(self):
        keeper, child, _ = self.start_managed("/bin/bash", {"PATH": "/nonexistent-tamok-path"})
        command = subprocess.check_output(["/bin/ps", "-o", "command=", "-p", str(child)], text=True).strip()
        self.assertTrue(command.startswith("-bash"), command)
        os.kill(child, signal.SIGHUP)
        keeper.wait(timeout=8)

    def test_failed_managed_start_has_no_ready_byte_or_endpoint(self):
        for shell, directory in [("/bin/bash", str(self.path / "missing")), ("/bin/echo", str(self.path))]:
            reply = subprocess.run([self.binary, "--managed-shell", shell, directory], cwd=self.path,
                                   env={}, capture_output=True, timeout=5)
            self.assertEqual(reply.returncode, 1)
            self.assertEqual(reply.stdout, b"")
            self.assertFalse(self.endpoint.exists())
            self.assertTrue(self.path.is_dir())

    def test_large_live_attach(self):
        self.check_large_live_attach(None)

    def test_large_live_attach_with_history(self):
        store = self.path.resolve() / "history"
        store.mkdir(mode=0o700)
        self.check_large_live_attach(store)
        self.assertEqual(sum(p.stat().st_size for p in store.iterdir()), 0)

    def check_large_live_attach(self, store):
        from recovery import logical

        size = (120, 40)
        lines = [f"D{i:05d}".encode() + b"x" * 94 for i in range(200)]
        wide = "e\u0301界".encode()
        (self.path / "batch").write_bytes(b"\x1bc" + b"\n".join(lines) + b"\n")
        (self.path / "foreground").write_bytes(
            b"cat batch\necho $$ > pid\nstty size > size-before\n"
            b"printf '" + wide + b"\\033]2;ready\\007'\n"
            b"IFS= read -r line\nprintf %s \"$line\" > input\nstty size > size-after\n"
            b"printf ' done\\n'\n")
        keeper = self.start(history_root=store)
        with closing(self.controller_connection(frame("A"))) as owner:
            receive(owner, b"rosta$ ")
            owner.sendall(frame("G"))
            type_bytes(owner, b"stty -echo\n")
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"/bin/bash foreground\n")
            reference = receive(owner, b"\x1b]2;ready\x07")
            pid = int((self.path / "pid").read_text())
            verify_executable(pid, "/bin/bash")
            self.assertEqual(int(subprocess.check_output(["ps", "-o", "tpgid=", "-p", str(pid)])), pid)

            def check_snapshot(stream, snapshot):
                text, cursor = logical(stream, size)
                restored, restored_cursor = logical(snapshot, size)
                self.assertEqual(restored_cursor, cursor)
                # This 200-row workload fits Ghostty's page-bounded history.
                # Compare every active and retained row, including graphemes.
                self.assertTrue(text == restored)
                self.assertTrue(lines[0] in restored and lines[-1] in restored and wide in restored)
                return cursor

            # A half-close fences exactly one frozen snapshot. The viewport
            # hint is deliberately smaller than the measured shell PTY.
            def frozen():
                with closing(self.attach(frame("A", 80, 24))) as reader:
                    reader.shutdown(socket.SHUT_WR)
                    return receive(reader)

            snapshot = frozen()
            self.assertGreater(len(snapshot), 16384)
            cursor = check_snapshot(reference, snapshot)
            self.assertEqual(cursor & 0xffff, 3)  # e + combining mark, then a two-column glyph
            # Edit the trailing half of the wide glyph in both headless grids.
            # This exercises cell occupancy independently of the restored cursor.
            overwrite = f"\x1b[{(cursor >> 16) + 1};3HZ".encode()
            edited = logical(snapshot + overwrite, size)
            self.assertTrue(edited == logical(reference + overwrite, size))
            self.assertTrue(edited[0].splitlines()[-1] == "e\u0301 Z".encode())
            if store:
                spill = subprocess.check_output([self.binary, "--read-history", str(keeper.pid)],
                                                env={"TAMOK_KEEPER_HISTORY_ROOT": str(store)}, timeout=5)
                self.assertTrue(lines[0] + b"\n" in spill and lines[-1] not in spill)

            # Leave this viewer inside its snapshot while the foreground
            # reader finishes. Its queued incremental bytes must follow it.
            with closing(self.attach(frame("A", 80, 24))) as returning:
                first = returning.recv(1)
                self.assertEqual(len(first), 1)
                type_bytes(owner, b"controller-only\n")
                tail = receive(owner, b"rosta$ ")
                live = first + receive(returning, b"rosta$ ")
                self.assertTrue(live == snapshot + tail)
                check_snapshot(reference + tail, frozen())
            self.assertTrue((self.path / "input").read_bytes() == b"controller-only")
            for name in ("size-before", "size-after"):
                self.assertEqual((self.path / name).read_text(), "40 120\n")
            # Keep a second observer inside the snapshot. Pace five bursts on
            # the healthy observer's real prompts, then require EOF on the
            # stalled socket with its write side still open.
            with closing(self.attach(frame("A"))) as slow:
                self.assertEqual(len(slow.recv(1)), 1)
                for _ in range(5):
                    type_bytes(owner, b"cat batch\n")
                    burst = receive(owner, b"rosta$ ")
                    self.assertTrue(lines[-1] in burst)
                buffered = len(receive(slow)) + 1
                self.assertLessEqual(buffered, 16384 + 1)
            self.assertTrue(b"rosta$ " in frozen())
            # The child exits with a final snapshot still pending on a peer.
            with closing(self.attach(frame("A"))) as stalled_at_exit:
                self.assertEqual(len(stalled_at_exit.recv(1)), 1)
                type_bytes(owner, b"exit 0\n")
                receive(owner)
                self.assertEqual(keeper.wait(timeout=5), 0)
        self.assertFalse(self.endpoint.exists())
        print(f"live_snapshot_bytes={len(snapshot)} history={bool(store)} "
              f"foreground_cursor_and_prompt=True size=120x40", flush=True)

    def test_raw_send_display_print_and_detach_frames(self):
        keeper = self.start()
        with closing(self.controller_connection(frame("A"))) as owner:
            receive(owner, b"rosta$ ")
            owner.sendall(frame("G"))
            # R sends raw bytes without forced Enter or bracketed paste, even while a controller is attached.
            payload = b"printf 'RAW_%s\\n' OK_123\r"
            with closing(self.controller_connection(frame("R", len(payload) >> 8, len(payload) & 0xff))) as sender:
                self.assertEqual(receive(sender, frame("G")), frame("G"))
                sender.sendall(payload)
                self.assertEqual(receive(sender), frame("T"))
            receive(owner, b"RAW_OK_123\r\n")

            # M injects display-only bytes into the virtual terminal and live viewers without reaching PTY stdin.
            type_bytes(owner, b"IFS= read -r after_print; printf '%s' \"$after_print\" > after-print\r")
            time.sleep(.05)
            banner = b"\r\n[DISPLAY_ONLY_BANNER]\r\n"
            with closing(self.controller_connection(frame("M", len(banner) >> 8, len(banner) & 0xff))) as printer:
                self.assertEqual(receive(printer, frame("G")), frame("G"))
                printer.sendall(banner)
                self.assertEqual(receive(printer), frame("T"))
            receive(owner, b"[DISPLAY_ONLY_BANNER]")
            with closing(self.attach(frame("S"))) as snap:
                self.assertIn(b"[DISPLAY_ONLY_BANNER]", receive(snap))
            # Complete the read with a real R write to prove M never wrote to PTY stdin.
            line = b"stdin-clean\r"
            with closing(self.controller_connection(frame("R", len(line) >> 8, len(line) & 0xff))) as sender:
                self.assertEqual(receive(sender, frame("G")), frame("G"))
                sender.sendall(line)
                self.assertEqual(receive(sender), frame("T"))
            receive(owner, b"rosta$ ")
            self.assertEqual((self.path / "after-print").read_bytes(), b"stdin-clean")

            # X detaches the active controller cleanly without terminating the underlying shell. Its stream ends
            # with an OSC terminals ignore, so a client that reattaches dropped viewers stays detached.
            with closing(self.controller_connection(frame("X"))) as detacher:
                self.assertEqual(receive(detacher), frame("T"))
            self.assertEqual(receive(owner), b"\x1b]7502;released\x07")

        # Shell is still alive after detach and a new controller can take over cleanly.
        self.assertIsNone(keeper.poll())
        with closing(self.controller_connection(frame("L", 80, 24))) as next_owner:
            self.assertEqual(next_owner.recv(4), frame("G"))
            type_bytes(next_owner, b"exit 0\r")
            receive(next_owner)
        self.assertEqual(keeper.wait(timeout=5), 0)

    def test_wide_attach_and_resize_220x70(self):
        keeper = self.start()
        with closing(self.controller_connection(wide_attach(220, 70))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"stty size\r")
            receive(owner, b"70 220\r\n")
            # Resize wider via 'Q' to 260x80 and confirm live PTY updated.
            owner.sendall(bytes((1, ord("Q"), 0, 0, 1, 4, 0, 80)))
            type_bytes(owner, b"stty size\r")
            receive(owner, b"80 260\r\n")
            # Out-of-bounds 501x80 must be ignored without dropping the session.
            owner.sendall(bytes((1, ord("Q"), 0, 0, 1, 245, 0, 80)))
            type_bytes(owner, b"stty size\r")
            receive(owner, b"80 260\r\n")
            type_bytes(owner, b"exit 0\r")
            receive(owner)
        self.assertEqual(keeper.wait(timeout=5), 0)

    def test_input_while_the_child_does_not_read_keeps_the_controller(self):
        # A program busy redrawing reads no input, so its PTY input queue fills. The keeper holds the keystroke
        # that does not fit, stops reading this viewer until the child reads again, and keeps every byte in order
        # instead of dropping the controller (which Workspace showed as "Terminal disconnected").
        keeper = self.start()
        with closing(self.controller_connection(wide_attach())) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"stty raw -echo; sleep 2; head -c 3000 | wc -c | tr 0-9 a-j; stty sane\r")
            time.sleep(.5)
            type_bytes(owner, b"x" * 3000)  # far more than the input queue holds while the child sleeps
            receive(owner, b"daaa")  # 3000, all of it delivered after the child reads again
            type_bytes(owner, b"echo still-$((40+2))\r")
            receive(owner, b"still-42")
            type_bytes(owner, b"exit 0\r")
            receive(owner)
        self.assertEqual(keeper.wait(timeout=5), 0)

    def test_a_controller_that_hangs_up_behind_a_held_key_frees_control(self):
        # The keeper reads nothing from a controller while it holds that controller's key, so only a write shows
        # the controller hung up. A new attach must not be refused as busy behind a dead controller.
        keeper = self.start()
        owner = self.controller_connection(wide_attach())
        self.assertEqual(owner.recv(4), frame("G"))
        receive(owner, b"rosta$ ")
        # The PTY takes about 1 KiB while the child sleeps; what the closed connection still held is gone with it.
        type_bytes(owner, b"stty raw -echo; sleep 3; head -c 500 > /dev/null; stty sane; echo after-$((40+2))\r")
        time.sleep(.5)
        type_bytes(owner, b"x" * 2000)
        self.hang_up(owner)
        time.sleep(.3)
        with closing(self.controller_connection(wide_attach())) as again:
            self.assertEqual(again.recv(4), frame("G"))
            receive(again, b"after-42")
        self.assertIsNone(keeper.poll())

    def test_a_released_controller_gets_the_trailer_even_while_backed_up(self):
        # Workspace stays detached only if the trailer arrives. A controller that reads nothing while the program
        # floods output has a full socket and queued output; the release must still end with the trailer.
        keeper = self.start()
        owner = self.controller_connection(wide_attach())
        self.assertEqual(owner.recv(4), frame("G"))
        receive(owner, b"rosta$ ")
        type_bytes(owner, b"stty -echo; yes 0123456789abcdef | head -c 50000; echo\r")
        time.sleep(.5)  # the socket fills and the rest waits in the keeper's queue, short of an overflow
        with closing(self.controller_connection(frame("X"))) as detacher:
            self.assertEqual(receive(detacher), frame("T"))
        data, deadline = bytearray(), time.monotonic() + 8
        while time.monotonic() < deadline:
            chunk = owner.recv(65536)
            if not chunk:
                break
            data.extend(chunk)
        self.assertTrue(data.endswith(b"\x1b]7502;released\x07"), data[-40:])
        self.hang_up(owner)
        self.assertIsNone(keeper.poll())

    def test_a_stalled_controller_is_dropped_and_a_new_attach_repaints_the_screen(self):
        # A viewer that stops reading while the program floods output falls a full FIFO behind, and the keeper
        # drops it rather than block the session. Workspace then attaches again, and the new grant's grid
        # carries the screen as it is now.
        keeper = self.start()
        owner = self.controller_connection(wide_attach())
        self.assertEqual(owner.recv(4), frame("G"))
        receive(owner, b"rosta$ ")
        type_bytes(owner, b"stty -echo; yes 0123456789abcdef | head -c 1000000; echo; echo flood-$((40+2))\r")
        time.sleep(1.5)  # read nothing while the flood fills the socket and the keeper's FIFO
        drained, deadline = 0, time.monotonic() + 10
        while time.monotonic() < deadline:
            chunk = owner.recv(65536)
            if not chunk:
                break
            drained += len(chunk)
        else:
            self.fail("the stalled controller was not dropped")
        self.assertLess(drained, 1000000, "the keeper must not buffer the whole flood for a stalled viewer")
        owner.close()
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:  # the flood ends while no viewer is attached
            with closing(self.attach(frame("S"))) as snap:
                if b"flood-42" in receive(snap):
                    break
            time.sleep(.1)
        else:
            self.fail("the flood did not end")
        with closing(self.controller_connection(wide_attach())) as again:
            self.assertEqual(again.recv(4), frame("G"))
            receive(again, b"flood-42")
            type_bytes(again, b"stty echo; exit 0\r")
            receive(again)
        self.assertEqual(keeper.wait(timeout=5), 0)

    # Every row is drawn to the session's full width, then a second pass draws each row from the third column
    # and leaves the first two alone, as a program does that repaints only what it changed.
    FULL = r"""python3 -c 'import os
c, r = os.get_terminal_size()
print("\x1b[?1049h" + "".join(f"\x1b[{y};1H" + chr(97 + y % 26) * c for y in range(r - 1, 0, -1)) + f"\x1b[{r};3Hfull-{c}", end="", flush=True)
input()
print("".join(f"\x1b[{y};3Hrow {y}\x1b[K" for y in range(1, r)) + f"\x1b[{r};3Hpart-ok", end="", flush=True)
input()'"""

    def grid(self, cols, rows):
        """The session's screen as a new viewer of the same size gets it."""
        terminal = Terminal(cols, rows)
        self.addCleanup(terminal.close)
        with closing(self.attach(frame("S"))) as snap:
            terminal.write(receive(snap)[8:])
        return terminal.state()

    def assert_shows_grid(self, terminal, read, cols, rows, marker):
        """Feeds the viewer's stream to its terminal until the terminal shows what the grid holds."""
        deadline = time.monotonic() + 5
        while True:
            read(terminal)
            grid = self.grid(cols, rows)
            if (marker in "\n".join(grid[0]) and terminal.state() == grid) or time.monotonic() > deadline:
                break
        self.assertIn(marker, "\n".join(grid[0]))
        self.assertEqual(terminal.state(), grid)

    @staticmethod
    def read_socket(sock):
        def read(terminal):
            while select.select([sock], [], [], .1)[0]:
                data = sock.recv(65536)
                if not data:
                    raise EOFError("viewer dropped")
                terminal.write(data)
        return read

    def test_a_narrower_viewer_keeps_no_leftovers_after_the_size_comes_back(self):
        self.start()
        (self.path / "draw").write_text(self.FULL)
        with closing(self.controller_connection(wide_attach(157, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            narrow = Terminal(157, 40)
            self.addCleanup(narrow.close)
            with closing(self.attach(frame("A", 157, 40))) as viewer:
                read = self.read_socket(viewer)
                read(narrow)
                owner.sendall(wide_resize(159, 40))
                type_bytes(owner, b". ./draw\r")
                receive(owner, b"full-159")
                read(narrow)
                # Lines of 159 columns wrap in a terminal of 157, which is what the size change back must undo.
                self.assertNotEqual(narrow.state(), self.grid(157, 40))
                owner.sendall(wide_resize(157, 40))
                type_bytes(owner, b"\r")
                receive(owner, b"part-ok")
                self.assert_shows_grid(narrow, read, 157, 40, "part-ok")

    def test_a_resize_inside_an_escape_sequence_repaints_after_it(self):
        # Drawn between the two halves, the repaint would cut the sequence and leave its end on the screen as text.
        self.start()
        with closing(self.controller_connection(wide_attach(157, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            terminal = Terminal(157, 40)
            self.addCleanup(terminal.close)
            terminal.write(receive(owner, b"rosta$ "))
            type_bytes(owner, b"stty -echo; printf 'first%s\\033[3' -half; read x; printf '1mred%s\\n' -text\r")
            terminal.write(receive(owner, b"first-half\x1b[3"))
            terminal.resize(150, 40)
            owner.sendall(wide_resize(150, 40))
            self.assertFalse(select.select([owner], [], [], .4)[0], "repainted inside the sequence")
            type_bytes(owner, b"\r")
            self.assert_shows_grid(terminal, self.read_socket(owner), 150, 40, "first-halfred-text")

    def test_a_repaint_is_one_synchronized_update_and_leaves_the_programs_own_alone(self):
        self.start()
        with closing(self.controller_connection(wide_attach(157, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"stty -echo; printf 'out%s' side; read x; printf '\\033[?2026hin%s' side; read x\r")
            receive(owner, b"outside")

            def repaint(cols):
                owner.sendall(wide_resize(cols, 40))
                data = b""
                while select.select([owner], [], [], .5)[0]:
                    data += owner.recv(65536)
                return data

            data = repaint(150)
            self.assertTrue(data.startswith(b"\x1b[?2026h") and data.endswith(b"\x1b[?2026l"), data[:40] + data[-40:])
            # The size changes just before the program begins its update, so the repaint falls inside it.
            owner.sendall(wide_resize(140, 40))
            type_bytes(owner, b"\r")
            receive(owner, b"\x1b[?2026hinside")
            data = b""
            while select.select([owner], [], [], .5)[0]:
                data += owner.recv(65536)
            self.assertIn(b"\x1b[J", data)
            self.assertNotIn(b"\x1b[?2026", data)

    def test_a_resize_does_not_cost_a_slow_viewer_its_connection(self):
        # While the viewer reads nothing, the socket and the queue hold the program's redraw or the repaint, not both.
        self.start()
        (self.path / "draw").write_text(r"""python3 -c 'import os
def draw(end):
    c, r = os.get_terminal_size()
    print("\x1b[?1049h\x1b[H" + "".join(f"\x1b[{y};1H" + "".join(f"\x1b[38;2;{x};{y};200m{end[0] * 3}" for x in range(100, 100 + c // 3))
        for y in range(1, r)) + f"\x1b[0m\x1b[{r};3H" + end, end="", flush=True)
draw("dense")
input()
draw("again")
input()'""")
        with closing(self.controller_connection(wide_attach(156, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            terminal = Terminal(156, 40)
            self.addCleanup(terminal.close)
            terminal.write(receive(owner, b"rosta$ "))
            type_bytes(owner, b"stty -echo; . ./draw\r")
            read = self.read_socket(owner)
            self.assert_shows_grid(terminal, read, 156, 40, "dense")
            terminal.resize(150, 40)
            owner.sendall(wide_resize(150, 40))
            time.sleep(.3)
            # The keeper reads no input from a viewer it still has output for, so another connection sends Return.
            with closing(self.controller_connection(frame("R", 0, 1))) as sender:
                self.assertEqual(receive(sender, frame("G")), frame("G"))
                sender.sendall(b"\r")
                self.assertEqual(receive(sender), frame("T"))
            time.sleep(.5)
            self.assert_shows_grid(terminal, read, 150, 40, "again")

    def attached_terminal(self, cols, rows):
        """The native `rosta-attach` in a terminal whose size the test changes in two steps, as an emulator does:
        first its own grid, then the PTY's."""
        import pty
        attach = Path(self.binary).with_name("rosta-attach")
        if self.mode != "--shell" or not attach.is_file():
            self.skipTest("rosta-attach needs the plain shell keeper and its own binary")
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.set_pty_size(master, cols, rows)
        client = subprocess.Popen([str(attach), "--connect", str(self.endpoint)],
                                  stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
        os.close(slave)
        self.addCleanup(stop_process, client)
        terminal = Terminal(cols, rows)
        self.addCleanup(terminal.close)

        def read(terminal):
            while select.select([master], [], [], .1)[0]:
                terminal.write(os.read(master, 65536))

        self.assert_shows_grid(terminal, read, cols, rows, "rosta$")
        return client, master, terminal, read

    @staticmethod
    def set_pty_size(fd, cols, rows):
        import fcntl, struct, termios
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def test_output_between_the_halves_of_a_wide_resize_reaches_the_controller(self):
        self.start()
        with closing(self.controller_connection(wide_attach(157, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"stty -echo; sleep .5; printf 'mid%s\\n' dle\r")
            half = wide_resize(159, 40)
            owner.sendall(half[:4])
            receive(owner, b"middle")
            owner.sendall(half[4:])
            type_bytes(owner, b"stty size\r")
            receive(owner, b"40 159")

    def test_a_resize_is_not_a_screen_dump_in_a_read_only_progressive_stream(self):
        # `rosta tail` prints this stream as a log.
        self.start()
        with closing(self.controller_connection(wide_attach(120, 40))) as owner:
            self.assertEqual(owner.recv(4), frame("G"))
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"stty -echo; printf 'before%s\\n' -tail\r")
            receive(owner, b"before-tail")
            with closing(self.attach(frame("F"))) as tail:
                receive(tail, b"\x01E")
                owner.sendall(wide_resize(100, 40))
                type_bytes(owner, b"printf 'after%s\\n' -resize\r")
                self.assertNotIn(b"before-tail", receive(tail, b"after-resize"))

    def test_rosta_attach_keeps_no_leftovers_from_output_that_crossed_a_resize(self):
        self.start()
        (self.path / "draw").write_text(self.FULL)
        client, master, terminal, read = self.attached_terminal(159, 40)
        # The terminal is already narrower when the lines drawn for the old width reach it.
        terminal.resize(157, 40)
        os.write(master, b". ./draw\r")
        deadline = time.monotonic() + 5
        while "full-159" not in "\n".join(self.grid(159, 40)[0]) and time.monotonic() < deadline:
            pass
        read(terminal)
        self.set_pty_size(master, 157, 40)
        client.send_signal(signal.SIGWINCH)
        os.write(master, b"\r")
        self.assert_shows_grid(terminal, read, 157, 40, "part-ok")

    def test_rosta_attach_keeps_no_leftovers_from_a_resize_that_ends_at_the_old_size(self):
        self.start()
        (self.path / "draw").write_text(self.FULL)
        client, master, terminal, read = self.attached_terminal(159, 40)
        os.write(master, b". ./draw\r")
        self.assert_shows_grid(terminal, read, 159, 40, "full-159")
        # The terminal cuts its rows and is back before the client reads the new size: the session never changed.
        terminal.resize(157, 40)
        terminal.resize(159, 40)
        self.assertNotEqual(terminal.state(), self.grid(159, 40))
        client.send_signal(signal.SIGWINCH)
        self.assert_shows_grid(terminal, read, 159, 40, "full-159")

    def test_shell_exit_code(self):
        keeper = self.start()
        with closing(self.controller_connection(frame("A"))) as owner:
            receive(owner, b"rosta$")
            owner.sendall(frame("G"))
            type_bytes(owner, b"exit 17\n")
            receive(owner)
        self.assertEqual(keeper.wait(timeout=5), 17)
        self.assertFalse(self.endpoint.exists())

    def test_lifecycle(self):
        work = self.path / "work"
        work.mkdir()
        (self.path / ".bashrc").write_text("touch startup-file-ran\n")
        keeper = self.start()
        endpoint = self.endpoint.stat()
        self.assertEqual(endpoint.st_mode & 0o777, 0o600)

        with closing(self.controller_connection(frame("A", 120, 40))) as owner:
            receive(owner, b"rosta$")
            owner.sendall(frame("G"))
            type_bytes(owner, b"stty -echo\n")
            receive(owner, b"rosta$ ")
            type_bytes(owner, b"env > environment; cd work; printf '%s\\n' \"$$\" \"$PPID\" > before; pwd -P >> before; "
                              b"stty size > initial-size; printf '\\033[2J\\033[Hshell-ready\\n'\n")
            receive(owner, b"rosta$ ")
            pid, ppid, cwd = (work / "before").read_text().splitlines()
            verify_executable(int(pid), "/bin/bash")
            self.assertEqual(int(ppid), keeper.pid)
            self.assertEqual(Path(cwd), work.resolve())
            self.assertEqual((work / "initial-size").read_text(), "40 120\n")
            env = dict(line.split("=", 1) for line in (self.path / "environment").read_text().splitlines())
            self.assertEqual(Path(env["HOME"]).resolve(), self.path.resolve())
            self.assertEqual(env["HISTFILE"], "/dev/null")
            self.assertNotIn("TAMOK_TEST_SENTINEL", env)
            self.assertFalse((self.path / "startup-file-ran").exists())

            owner.sendall(frame("R", 90, 30))
            type_bytes(owner, b"printf 'waiting-for-line\\n'; IFS= read -r line; printf '%s' \"$line\" > received\n")
            receive(owner, b"waiting-for-line\r\n")

            # Bash is blocked in read. Any viewer-generated keystroke will
            # appear in 'received' alongside the returning controller's line.
            with closing(self.attach(frame("W"))) as watch:
                self.assertEqual(receive(watch, b"\n"), b"none\n")
                watch.sendall(frame("I", ord("w")))
                self.assertEqual(receive(watch), b"")
            with closing(self.controller_connection(frame("A", 80, 24))) as other:
                other.sendall(frame("G"))
                before = receive(other)  # Busy grant closes only the contender.
            self.assertIn(b"shell-ready", before)
            self.assertIn(b"waiting-for-line", before)
            with closing(self.attach(frame("A"))) as legacy:
                legacy.sendall(frame("K", ord("a")))
                self.assertEqual(receive(legacy), before)
            with closing(self.attach(frame("A", 79, 23))) as reader:
                reader.sendall(frame("R", 70, 20) + frame("I", ord("x")))
                self.assertEqual(receive(reader), before)
            owner.shutdown(socket.SHUT_WR)
            receive(owner)

        # All viewers reached EOF. Neither launch mode may replace this endpoint.
        for args in ([self.mode], []):
            self.assertEqual(subprocess.run([self.binary, *args], cwd=self.path, timeout=5).returncode, 1)
            self.assertTrue(os.path.samestat(self.endpoint.stat(), endpoint))
        with closing(self.controller_connection(frame("A", 90, 30))) as returning:
            with closing(self.attach(frame("A", 80, 24))) as second:
                second.shutdown(socket.SHUT_WR)
                self.assertEqual(receive(second), before)
            self.assertEqual(returning.recv(len(before), socket.MSG_WAITALL), before)
            returning.sendall(frame("G"))
            type_bytes(returning, b"controller-only\n")
            receive(returning, b"rosta$ ")
            self.assertEqual((work / "received").read_bytes(), b"controller-only")
            type_bytes(returning, b"printf '%s\\n' \"$$\" \"$PPID\" > after; pwd -P >> after; stty size > retained-size\n")
            receive(returning, b"rosta$ ")
            self.assertEqual((work / "after").read_bytes(), (work / "before").read_bytes())
            self.assertEqual((work / "retained-size").read_text(), "30 90\n")
            returning.sendall(frame("R", 100, 32))
            type_bytes(returning, b"stty size > new-size; printf 'shell-finished\\n'; exit\n")
            self.assertIn(b"shell-finished", receive(returning))
        self.assertEqual(keeper.wait(timeout=5), 0)
        self.assertEqual((work / "new-size").read_text(), "32 100\n")
        self.assertFalse(self.endpoint.exists())
        with self.assertRaises(ProcessLookupError):
            os.kill(int(pid), 0)
        print(f"shell_pid={pid} parent={ppid} cwd_retained=work clean_exit=true "
              f"socket_inode={endpoint.st_ino} sizes=120x40,90x30,100x32 "
              f"snapshot_bytes={len(before)} snapshot_sha256={hashlib.sha256(before).hexdigest()}", flush=True)

    def test_rosta_attach_connect_and_detach(self):
        if self.mode != "--shell":
            return
        attach = Path(self.binary).with_name("rosta-attach")
        if not attach.is_file():
            self.skipTest("rosta-attach binary not present alongside keeper")
        import fcntl, pty, select, struct, termios
        self.start()
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        client = subprocess.Popen(
            [str(attach), "--connect", str(self.endpoint)],
            stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
        )
        os.close(slave)
        self.addCleanup(stop_process, client)
        buf = b""
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and b"\x1b[?1049h" not in buf:
            ready, _, _ = select.select([master], [], [], 0.1)
            if ready:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf += chunk
        self.assertIn(b"\x1b[?1049h", buf)
        os.write(master, b"printf 'ATTACH_''OK\\n'\r")
        buf = b""
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and b"ATTACH_OK" not in buf:
            ready, _, _ = select.select([master], [], [], 0.1)
            if ready:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf += chunk
        self.assertIn(b"ATTACH_OK", buf)
        os.write(master, b"\x1d")
        self.assertEqual(client.wait(timeout=3), 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
