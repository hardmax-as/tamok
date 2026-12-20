"""Drive the installed command name through pipes and real terminal descriptors."""
import fcntl
import os
from pathlib import Path
import select
import signal
import socket
import struct
import subprocess
import tempfile
import termios
import time
import unittest

from shell_test import KEEPER, frame, receive, stop_process, type_bytes

ROSTA = Path(os.environ["EVIDENCE"]) / "bin" / "rosta"


def mode(fd):
    """The terminal settings a program can set. Darwin raises PENDIN in c_lflag whenever ICANON comes back on and
    clears it at the next read, so a restored terminal reports it until the shell reads again."""
    attributes = termios.tcgetattr(fd)
    attributes[3] &= ~termios.PENDIN
    return attributes


class Rosta(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory(dir="/tmp", prefix="rosta-")
        self.addCleanup(root.cleanup)
        self.root = Path(root.name).resolve()
        self.env = {
            "TAMOK_KEEPER_DIRECTORY": str(self.root),
            # Test the freshly built rosta CLI directly rather than any older ~/.local/bin/rosta-attach on the host.
            "TAMOK_ROSTA_ATTACH_SWIFT": "1",
        }

    def test_native_name_and_compatibility_link(self):
        build = Path(os.environ["EVIDENCE"])
        native = build / "rosta"
        legacy = build / "zig-keeper"
        self.assertFalse(legacy.is_symlink())
        self.assertTrue(legacy.samefile(native))
        for path in (native, legacy):
            result = subprocess.run([path, "--invalid"], capture_output=True, timeout=5, cwd=self.root)
            self.assertEqual(result.returncode, 2)
            self.assertTrue(result.stderr.startswith(b"usage: rosta "))

    def start(self, name="first", mode="--shell"):
        session = self.root / name
        session.mkdir(mode=0o700)
        keeper = subprocess.Popen([KEEPER, mode], cwd=session, env={})
        self.addCleanup(stop_process, keeper)
        until = time.monotonic() + 8
        while time.monotonic() < until:
            self.assertIsNone(keeper.poll())
            try:
                with self.connect(name, frame("S")) as sock:
                    if b"rosta$ " in receive(sock):
                        return keeper
            except (FileNotFoundError, ConnectionRefusedError):
                pass
            time.sleep(.02)
        self.fail("keeper never reached its prompt")

    def connect(self, name, request):
        sock = socket.socket(socket.AF_UNIX)
        try:
            sock.settimeout(5)
            sock.connect(str(self.root / name / "keeper.v1"))
            sock.sendall(request)
            return sock
        except BaseException:
            sock.close()
            raise

    def run_cli(self, *args, stdin=b"", check=True):
        return subprocess.run([ROSTA, *args], env=self.env, input=stdin, capture_output=True,
                              timeout=10, check=check)

    def attach(self, name="first", columns=81, rows=23):
        master, slave = os.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        self.size(slave, columns, rows)
        saved = mode(slave)
        cli = subprocess.Popen([ROSTA, "attach", name], stdin=slave, stdout=slave,
                               stderr=subprocess.PIPE, env=self.env)
        self.addCleanup(cli.stderr.close)
        self.addCleanup(stop_process, cli)
        return cli, master, slave, saved

    @staticmethod
    def size(fd, columns, rows):
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    def until(self, fd, marker):
        until = time.monotonic() + 10
        data = b""
        while time.monotonic() < until and len(data) < 65536:
            if select.select([fd], [], [], .1)[0]:
                data += os.read(fd, 4096)
                if marker in data:
                    return
        self.fail("missing attached terminal checkpoint: %r" % marker)

    def test_attach_detach_resize_busy_and_restore(self):
        keeper = self.start()
        cli, master, slave, saved = self.attach()
        self.until(master, b"rosta$ ")
        self.assertNotEqual(mode(slave), saved)
        contender, _, other, initial = self.attach(columns=17, rows=9)
        self.assertNotEqual(contender.wait(8), 0)
        self.assertIn(b"owns keyboard or size", contender.stderr.read())
        self.assertEqual(mode(other), initial)
        os.write(master, b"stty size; printf 'one%s\\n' 42\r")
        self.until(master, b"23 81\r\none42")
        self.size(slave, 95, 30)
        cli.send_signal(signal.SIGWINCH)
        os.write(master, b"stty size; printf 'two%s\\n' 42\r")
        self.until(master, b"30 95\r\ntwo42")
        os.write(master, b"\x1dexit 99\r")
        self.assertEqual(cli.wait(8), 0)
        self.assertEqual(mode(slave), saved)
        self.assertIsNone(keeper.poll())

        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT, signal.SIGTSTP):
            cli, master, slave, saved = self.attach()
            self.until(master, b"two42")
            cli.send_signal(sig)
            cli.wait(8)
            self.assertEqual(mode(slave), saved)

        cli, master, slave, saved = self.attach()
        self.until(master, b"two42")
        os.write(master, b"exit 17\r")
        self.assertEqual(keeper.wait(8), 17)
        self.assertEqual(cli.wait(8), 0)
        self.assertEqual(mode(slave), saved)

    def test_moved_session_refuses_input_and_restores_terminal(self):
        self.start()
        cli, master, slave, saved = self.attach()
        self.until(master, b"rosta$ ")
        (self.root / "first").rename(self.root / "moved")
        os.write(master, b"touch unexpected\r")
        self.assertNotEqual(cli.wait(8), 0)
        self.assertIn(b"Session changed", cli.stderr.read())
        self.assertEqual(mode(slave), saved)
        self.assertFalse((self.root / "moved" / "unexpected").exists())

    def test_listing_and_paged_history_do_not_take_control_or_consume_stdin(self):
        self.start("zeta")
        self.start()
        with self.connect("first", frame("A") + frame("G")) as controller:
            receive(controller, b"rosta$ ")
            type_bytes(controller, b"for ((i=0;i<620;i++)); do printf 'row-%03d\\n' $i; done\r")
            receive(controller, b"row-619\r\n")
            type_bytes(controller, b"printf '\\033]7501;state=blocked:kind=question:app=codex:title=UmV2aWV3\\007'; read answer; echo \"got-$answer\"\r")
            # Wait on the keeper's report itself before starting the CLI.
            with self.connect("first", frame("W")) as watch:
                receive(watch, b"blocked\tquestion")
            untrusted_stdin = b"unexpected\n"
            listing = self.run_cli("ls", stdin=untrusted_stdin).stdout.splitlines()
            self.assertEqual(listing, [b"SESSION\tTITLE\tAGENT\tSTATE", b"first\tReview\tcodex\tblocked",
                                       b"zeta\tzeta\tterminal\tunknown"])
            history = self.run_cli("history", "first", stdin=untrusted_stdin).stdout.splitlines()
            self.assertEqual([row for row in history if row.startswith(b"row-")],
                             [b"row-%03d" % i for i in range(620)])
            self.assertNotEqual(self.run_cli("attach", "first", stdin=untrusted_stdin, check=False).returncode, 0)
            type_bytes(controller, b"expected\r")
            receive(controller, b"got-expected\r\n")

    def test_rejects_untrusted_paths_and_unsigned_managed_grant(self):
        self.start(mode="--managed-shell")
        cli, _, slave, saved = self.attach()
        self.assertNotEqual(cli.wait(8), 0)
        self.assertEqual(mode(slave), saved)
        (self.root / "linked").symlink_to(self.root / "first", target_is_directory=True)
        wrong = self.root / "sibling"
        wrong.mkdir(mode=0o700)
        for name in ("keeper.v1", "history.v1"):
            os.link(self.root / "first" / name, wrong / name)
        self.assertEqual(len(self.run_cli("ls").stdout.splitlines()), 2)
        for name in ("../first", "linked", "sibling"):
            self.assertNotEqual(self.run_cli("history", name, check=False).returncode, 0)
        (self.root / "first" / "history.v1").unlink()
        self.assertNotEqual(self.run_cli("history", "first", check=False).returncode, 0)
        self.root.chmod(0o755)
        self.assertNotEqual(self.run_cli("ls", check=False).returncode, 0)

    @staticmethod
    def _recv_exact(sock, count):
        buf = bytearray()
        while len(buf) < count:
            chunk = sock.recv(count - len(buf))
            if not chunk:
                raise EOFError("unexpected EOF")
            buf.extend(chunk)
        return bytes(buf)

    def _read_progressive_frame(self, sock, saw_handshake):
        hdr = self._recv_exact(sock, 4)
        self.assertEqual(hdr[0], 1)
        kind = chr(hdr[1])
        if kind == "B" and not saw_handshake:
            self.assertEqual(hdr[2:4], b"\x00\x00")
            return ("busy", None)
        if kind == "V":
            length = struct.unpack(">I", self._recv_exact(sock, 4))[0]
            payload = self._recv_exact(sock, length)
            return ("V", (hdr[2], hdr[3], payload))
        if kind == "Y":
            rest = self._recv_exact(sock, 16)
            anchor, available = struct.unpack(">QQ", rest)
            return ("Y", (hdr[2] == 1, anchor, available))
        if kind == "O":
            length = struct.unpack(">I", self._recv_exact(sock, 4))[0]
            payload = self._recv_exact(sock, length)
            return ("O", payload)
        if kind == "B":
            rest = self._recv_exact(sock, 16)
            older, seq, length = struct.unpack(">QII", rest)
            payload = self._recv_exact(sock, length)
            return ("B", (older, seq, payload))
        if kind == "E":
            total = struct.unpack(">Q", self._recv_exact(sock, 8))[0]
            return ("E", (hdr[2] == 1, total))
        self.fail(f"unexpected progressive frame kind: {kind!r}")

    def test_progressive_ready_newest_first_scrollback_and_unblocked_echo(self):
        self.start()
        # Generate > 2 MiB of distinct numbered lines in the 64 MiB history ring quickly via python3.
        with self.connect("first", frame("A") + frame("G")) as writer:
            receive(writer, b"rosta$ ")
            cmd = (
                b"python3 -c 'import sys; p=\"x\"*100; "
                b"sys.stdout.write(\"\".join(f\"line-{i:05d}-{p}\\n\" for i in range(22000))); "
                b"print(\"SEED_\" + \"READY\")'\r"
            )
            type_bytes(writer, cmd)
            until = time.monotonic() + 15
            while time.monotonic() < until:
                with self.connect("first", frame("S")) as snap:
                    if b"SEED_READY" in receive(snap):
                        break
                time.sleep(0.05)
            else:
                self.fail("timed out waiting for >2 MiB scrollback seed")

        # Reject malformed half-zero progressive attach and busy contender cleanly.
        with self.connect("first", bytes((1, ord("F"), 80, 0))) as bad:
            self.assertEqual(bad.recv(16), b"")

        t0 = time.monotonic()
        with self.connect("first", bytes((1, ord("F"), 80, 24))) as viewer:
            kind_v, (cols, rows, grid_vt) = self._read_progressive_frame(viewer, False)
            self.assertEqual(kind_v, "V")
            self.assertEqual((cols, rows), (80, 24))
            self.assertIn(b"SEED_READY", grid_vt)

            kind_y, (granted, anchor, available) = self._read_progressive_frame(viewer, True)
            ready_ms = (time.monotonic() - t0) * 1000.0
            self.assertEqual(kind_y, "Y")
            self.assertTrue(granted)
            self.assertGreater(anchor, 0)
            self.assertGreater(available, 2_000_000)
            self.assertLess(ready_ms, 500.0, f"ready took too long: {ready_ms:.1f}ms")

            # Contender requesting progressive control while busy gets explicit busy frame.
            with self.connect("first", bytes((1, ord("F"), 80, 24))) as contender:
                kind_busy, _ = self._read_progressive_frame(contender, False)
                self.assertEqual(kind_busy, "busy")

            # Immediately type into PTY while > 2 MiB of scrollback is still streaming.
            type_bytes(viewer, b"printf 'FAST_%s\\n' ECHO_OK\r")

            chunks = []
            prev_older = None
            expected_seq = 0
            live_buf = bytearray()
            echo_before_scrollback_end = False
            complete = None

            while complete is None or b"FAST_ECHO_OK" not in live_buf:
                kind, data = self._read_progressive_frame(viewer, True)
                if kind == "O":
                    live_buf.extend(data)
                    if b"FAST_ECHO_OK" in live_buf and complete is None:
                        echo_before_scrollback_end = True
                elif kind == "B":
                    older, seq, payload = data
                    self.assertEqual(seq, expected_seq)
                    expected_seq += 1
                    if prev_older is not None:
                        self.assertLess(older, prev_older)
                    prev_older = older
                    self.assertLessEqual(len(payload), 16384)
                    chunks.append(payload)
                elif kind == "E":
                    complete = data

            truncated, total_bytes = complete
            self.assertFalse(truncated)
            self.assertEqual(total_bytes, sum(len(c) for c in chunks))
            self.assertGreater(len(chunks), 100)
            self.assertIn(b"FAST_ECHO_OK", live_buf)
            self.assertTrue(echo_before_scrollback_end, "live echo should arrive before >2 MiB scrollback finishes")

            # Reconstruct oldest-to-newest and verify newest-first ordering + zero corruption.
            full = b"".join(reversed(chunks))
            self.assertIn(b"line-00000-", full)
            self.assertIn(b"line-21900-", full)
            self.assertLess(full.index(b"line-00000-"), full.index(b"line-21900-"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
