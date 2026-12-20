"""Real PTY endpoint tests. The private driver controls only its own synthetic child."""
import base64
from contextlib import ExitStack, contextmanager
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile
import time
import tty
import unittest

OSC = b"\x1b]7501;"
BEL = b"\x07"
ST = b"\x1b\\"
DA1 = b"\x1b[c"
DA1_REPLY = b"\x1b[?62;22c"
# vt-1.0.2/src/terminal/c/terminal.zig, "set program_status callback".
# These expectations are independent of the keeper executable.
CAPS = OSC + b"?:states=idle,working,done,blocked,error:kinds=permission,question,auth"
EMPTY = b"none\n"
BLOCKED = OSC + b"state=blocked:kind=permission:progress=40:app=fixture:title=UGxhbg==:msg=QXBwbHk/" + BEL
ROW = b"blocked\tpermission\t40\tfixture\tPlan\tApply?\n"
HEADER = struct.Struct("!cI")


def exact(sock, count):
    data = bytearray()
    while len(data) < count:
        part = sock.recv(count - len(data))
        if not part:
            raise EOFError("fixture channel closed")
        data.extend(part)
    return bytes(data)


def scripted_child():
    tty.setraw(0)
    with socket.socket(socket.AF_UNIX) as driver:
        driver.connect("status-driver")
        driver.settimeout(60)
        while True:
            op, size = HEADER.unpack(exact(driver, HEADER.size))
            if size > 256 * 1024:
                raise ValueError("fixture limit")
            if op == b"X":
                return
            if op == b"W":
                data = exact(driver, size)
                while data:
                    data = data[os.write(1, data):]
                driver.sendall(b".")
            elif op == b"R":
                # Capture every byte received on the slave, with a deadline
                # for a missing reply. A zero-length request checks for extras.
                seen = bytearray()
                deadline = time.monotonic() + (8 if size else .15)
                while time.monotonic() < deadline:
                    if not select.select([0], [], [], max(0, deadline - time.monotonic()))[0]:
                        break
                    seen.extend(os.read(0, 4096))
                    if len(seen) >= size:
                        break
                driver.sendall(struct.pack("!I", len(seen)) + seen)
            else:
                raise ValueError("invalid fixture operation")


class Endpoint(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.path = Path(stack.enter_context(tempfile.TemporaryDirectory(dir="/tmp", prefix="tm68-")))
        listener = stack.enter_context(socket.socket(socket.AF_UNIX))
        listener.settimeout(10)
        listener.bind(str(self.path / "status-driver"))
        listener.listen(1)
        self.keeper = subprocess.Popen([Path(os.environ["EVIDENCE"]) / "zig-keeper"], cwd=self.path)
        stack.callback(self.stop_keeper)
        self.driver, _ = listener.accept()
        stack.enter_context(self.driver)
        self.driver.settimeout(12)
        stack.callback(self.exit_child)

    def exit_child(self):
        if self.keeper.poll() is None:
            try:
                self.driver.sendall(HEADER.pack(b"X", 0))
                self.keeper.wait(timeout=2)
            except (OSError, subprocess.TimeoutExpired):
                pass

    def stop_keeper(self):
        if self.keeper.poll() is None:
            self.keeper.terminate()
        self.keeper.wait(timeout=5)

    def write_child(self, *chunks):
        for chunk in chunks:
            self.driver.sendall(HEADER.pack(b"W", len(chunk)) + chunk)
            self.assertEqual(exact(self.driver, 1), b".")

    def received(self, expected):
        self.driver.sendall(HEADER.pack(b"R", len(expected)))
        size, = struct.unpack("!I", exact(self.driver, 4))
        seen = exact(self.driver, size)
        self.assertEqual(seen, expected)
        return seen

    def fence(self):
        self.write_child(DA1)
        self.received(DA1_REPLY)

    @contextmanager
    def attach(self, op=b"W", args=b"\x50\x18"):
        with socket.socket(socket.AF_UNIX) as sock:
            sock.settimeout(8)
            sock.connect(str(self.path / "keeper.v1"))
            sock.sendall(b"\x01" + op + args)
            yield sock

    def expect_row(self, sock, row):
        self.assertEqual(exact(sock, len(row)), row)

    def test_one_shot_preview_is_framed_atomic_and_bounded(self):
        with self.attach(b"W", b"\1\0") as watch:
            self.expect_row(watch, b"screen-v1\nnone\n")
            # At 120 x 40 the rendered VT exceeds the live viewer's 16 KiB send budget.
            cell = "e\u0301\u0327".encode()
            self.write_child(b"\x1b[?1049h" + cell * 4700 + b"FROZEN")
            self.fence()
            with socket.socket(socket.AF_UNIX) as reader:
                reader.settimeout(5)
                reader.connect(str(self.path / "keeper.v1"))
                for byte in b"\1S\0\0":
                    reader.sendall(bytes([byte]))
                version, op, cols, rows, size = struct.unpack("!BcBBI", exact(reader, 8))
                self.assertEqual((version, op, cols, rows), (1, b"S", 120, 40))
                self.assertTrue(16384 < size <= 65536)
                # Leave the payload unread while the child changes its active buffer.
                self.write_child(b"\x1b[?1049l" + BLOCKED)
                self.expect_row(watch, ROW)
                payload = exact(reader, size)
                self.assertIn(b"FROZEN", payload)
                self.assertEqual(reader.recv(1), b"")
            self.received(b"")
            # Alternating truecolor attributes expand beyond the packet budget.
            self.write_child(b"\x1b[2J\x1b[H" + (b"\x1b[38;2;80;120;211ma\x1b[38;2;111;90;200mb" * 2300))
            self.fence()
            for op in (b"S", b"A"):
                with self.attach(op, b"\0\0") as reader:
                    self.assertEqual(reader.recv(1), b"")
            self.write_child(b"\x1b[2J\x1b[HRECOVERED")
            self.fence()
            with self.attach(b"S", b"\0\0") as reader:
                size, = struct.unpack("!I", exact(reader, 8)[4:])
                self.assertIn(b"RECOVERED", exact(reader, size))
                self.assertEqual(reader.recv(1), b"")
            self.received(b"")

    def test_probe_matrix_and_detached_report(self):
        # Fixed order, 120 x 40, zero then one then two acknowledged screen
        # attachments. Each pair of probes is immediately followed by DA1.
        self.write_child(b"READY")
        with ExitStack() as viewers:
            for count in range(3):
                if count:
                    screen = viewers.enter_context(self.attach(b"A"))
                    self.assertTrue(screen.recv(65536))
                self.write_child(b"\x1b", b"]75", b"01;?", BEL + OSC, b"?\x1b", b"\\" + DA1)
                seen = self.received(CAPS + BEL + CAPS + ST + DA1_REPLY)
                print(f"screen_viewers={count} child_received_hex={seen.hex()}", flush=True)
                self.received(b"")
                if count == 0:
                    self.write_child(BLOCKED[:12], BLOCKED[12:-1], BEL)
                    self.fence()
        with self.attach() as observer:
            self.expect_row(observer, ROW)
            self.write_child(OSC + b"state=working" + ST)
            self.expect_row(observer, b"working\t\t\t\t\t\n")
            self.received(b"")

    def test_split_across_last_detach(self):
        with self.attach(b"A") as screen:
            screen.recv(65536)
            prefix = OSC + b"state=blocked:kind=permission"
            self.write_child(prefix)
            self.assertEqual(exact(screen, len(prefix)), prefix)
            # Half-close and wait for the keeper to release the attachment.
            screen.shutdown(socket.SHUT_WR)
            self.assertEqual(screen.recv(1), b"")
        self.write_child(b":msg=SGk\x1b", b"\\")
        self.fence()
        with self.attach() as observer:
            self.expect_row(observer, b"blocked\tpermission\t\t\t\tHi\n")

    def test_broadcast_requires_a_new_root_prompt_after_a_child_or_shell_boundary(self):
        def proof():
            self.fence()
            with self.attach(b"P", bytes(2)) as reader:
                header = exact(reader, 8)
            self.assertEqual(header[:2], b"\x01P")
            return header[2], int.from_bytes(header[4:], "big")

        self.report("done", app="codex")
        self.assertEqual(proof()[0], 0)
        self.report("idle", app="codex")
        agent, revision = proof()
        self.assertEqual(agent, 2)
        self.assertGreater(revision, 0)
        self.report("blocked", "child", kind="permission")
        self.assertEqual(proof()[0], 0)
        self.report("clear", "child")
        self.assertEqual(proof()[0], 0)
        self.report("idle", app="codex")
        self.assertGreater(proof()[1], revision)
        self.write_child(b"\x1b]133;A" + BEL)
        self.assertEqual(proof()[0], 0)

    def test_root_lifetime_and_advertised_values(self):
        with self.attach() as observer:
            self.expect_row(observer, EMPTY)
            for state in (b"idle", b"working", b"done", b"error"):
                self.write_child(OSC + b"state=" + state + BEL)
                self.expect_row(observer, state + b"\t\t\t\t\t\n")
            for kind in (b"auth", b"question", b"permission"):
                self.write_child(OSC + b"state=blocked:kind=" + kind + ST)
                self.expect_row(observer, b"blocked\t" + kind + b"\t\t\t\t\n")
            for clear in (OSC + b"state=clear" + ST, b"\x1b]133;A;redraw=0" + BEL, b"\x1bc"):
                self.write_child(BLOCKED)
                self.expect_row(observer, ROW)
                self.write_child(b"\x1b[?1049h\x1b[!p\x1b[?1049l")
                self.fence()
                with self.attach() as latest:
                    self.expect_row(latest, ROW)
                self.write_child(clear)
                self.expect_row(observer, EMPTY)
            self.write_child(BLOCKED)
            self.expect_row(observer, ROW)
            self.driver.sendall(HEADER.pack(b"X", 0))
            self.expect_row(observer, EMPTY)
            self.assertEqual(observer.recv(1), b"")
            self.assertEqual(self.keeper.wait(timeout=5), 0)

    def test_bounds_recovery_and_read_only_watch(self):
        with self.attach() as observer:
            self.expect_row(observer, EMPTY)
            self.write_child(BLOCKED)
            self.expect_row(observer, ROW)
            for invalid in (b"state=clear:id=bad!", b"state=clear:id=bad//path", b"state=clear:msg=/w==",
                            b"state=clear:future=\xff", b"state=clear:msg=Cg==", b"state=clear:title=A", b"state=clear:app=" + b"a"*33,
                            b"state=clear:title=" + base64.b64encode(b"x"*193),
                            b"state=clear:msg=" + base64.b64encode(b"x"*2049),
                            b"state=clear:" + b"x"*4096):
                self.write_child(OSC + invalid + ST)
            self.write_child(OSC + b"state=clear\x18", OSC + b"state=clear\x1b[31m",
                             b"\x1b]7577;cmd=ignore" + BEL, b"\x1b]52;c;QQ==" + BEL)
            self.fence()
            with self.attach() as latest:
                self.expect_row(latest, ROW)
                latest.sendall(b"\x01Ka\x00")
                self.assertEqual(latest.recv(1), b"")
            self.received(b"")
            # Markup stays literal, bidi formatting drops out, and ø survives.
            msg = base64.b64encode("Q<b>\u202eø".encode())
            self.write_child(OSC + b"state=done:msg=" + msg + BEL)
            self.expect_row(observer, "done\t\t\t\t\tQ<b>ø\n".encode())

    def test_slow_and_excess_watchers_are_isolated(self):
        message = b"x" * 2048
        update = OSC + b"state=working:msg=" + base64.b64encode(message) + BEL
        row = b"working\t\t\t\t\t" + message + b"\n"
        with self.attach() as healthy, self.attach() as slow:
            self.expect_row(healthy, EMPTY)
            self.expect_row(slow, EMPTY)
            slow.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
            # The keeper admits six simultaneous viewers, including these two observers.
            with ExitStack() as other_watchers:
                for _ in range(4):
                    self.expect_row(other_watchers.enter_context(self.attach()), EMPTY)
                try:
                    with self.attach() as excess:
                        self.assertEqual(excess.recv(1), b"")
                except (ConnectionResetError, BrokenPipeError):
                    pass
            for _ in range(64):
                self.write_child(update)
                self.expect_row(healthy, row)
            drained = 0
            while chunk := slow.recv(4096):
                drained += len(chunk)
                self.assertLess(drained, 64 * len(row))
            with self.attach() as reattached:
                self.expect_row(reattached, row)
            self.fence()


    def report(self, state, path=None, **fields):
        parts = [b"state=" + state.encode()]
        if path is not None:
            parts.append(b"id=" + path.encode())
        for key, value in fields.items():
            data = value.encode()
            if key in ("title", "msg"):
                data = base64.b64encode(data)
            parts.append(key.encode() + b"=" + data)
        self.write_child(OSC + b":".join(parts) + ST)

    def detail(self, index):
        with self.attach(b"D", bytes((index, 0))) as sock:
            row = bytearray()
            while part := sock.recv(2529):
                row.extend(part)
                self.assertLessEqual(len(row), 2529)
        return bytes(row)

    def test_hierarchy_inheritance_siblings_and_recency(self):
        self.report("idle", app="root")
        self.report("working", "job", app="builder")
        self.report("error", "jobs", msg="independent")
        self.report("blocked", "job/missing/a", kind="auth", msg="A")
        self.fence()
        with self.attach() as watch:
            row_a = b"blocked\tauth\t\tbuilder\t\tA\n"
            self.expect_row(watch, row_a)
            self.report("blocked", "job/b", kind="question", msg="B")
            self.expect_row(watch, b"blocked\tquestion\t\tbuilder\t\tB\n")
            self.report("blocked", "job/missing/a", kind="auth", msg="A")
            self.expect_row(watch, row_a)
            self.assertEqual(self.detail(3), b"job/b\tblocked\tquestion\t\tbuilder\t\tB\n")
            self.assertEqual(self.detail(4), b"job/missing/a\t" + row_a)
            self.report("idle", "job")  # Complete replacement removes builder.
            self.expect_row(watch, row_a.replace(b"builder", b"root"))
            self.report("idle", "job/missing", app="near")
            self.expect_row(watch, row_a.replace(b"builder", b"near"))
            self.report("clear", "job/missing")
            self.expect_row(watch, b"blocked\tquestion\t\troot\t\tB\n")
            self.report("clear", "job")
            self.expect_row(watch, b"error\t\t\troot\t\tindependent\n")
            self.assertEqual(self.detail(1), b"jobs\terror\t\t\troot\t\tindependent\n")
            self.assertEqual(self.detail(2), EMPTY)
            self.report("clear")
            self.expect_row(watch, EMPTY)
            self.assertEqual(self.detail(0), EMPTY)
        self.received(b"")

    def test_prompt_exit_reset_and_urgency_across_records(self):
        self.report("done", "build/test")
        self.report("idle")
        self.report("error", "lint")
        self.report("working", "build", app="compiler")
        self.fence()
        with self.attach() as watch:
            self.expect_row(watch, b"working\t\t\tcompiler\t\t\n")
            self.report("blocked", "build/auth")
            self.expect_row(watch, b"blocked\t\t\tcompiler\t\t\n")
            self.write_child(b"\x1b]133;A" + BEL)
            self.expect_row(watch, b"error\t\t\t\t\t\n")
            self.assertEqual(self.detail(0), b"build/test\tdone\t\t\t\t\t\n")
            self.report("clear", "lint")
            self.expect_row(watch, b"done\t\t\t\t\t\n")
            self.write_child(b"\x1bc")
            self.expect_row(watch, EMPTY)
            self.report("done", "completed", title="Ferdig")
            done = b"done\t\t\t\tFerdig\t\n"
            self.expect_row(watch, done)
            self.report("working", "pending")
            self.expect_row(watch, b"working\t\t\t\t\t\n")
            self.driver.sendall(HEADER.pack(b"X", 0))
            self.expect_row(watch, done)
            self.assertEqual(watch.recv(1), b"")

    def test_id_limits_and_atomic_validation(self):
        at_limit = "/".join(["s" * 16] * 7 + ["x" * 9])
        self.assertEqual(len(at_limit), 128)
        for address in ("a" * 32, at_limit):
            self.report("done", address, app="ok")
        self.fence()
        with self.attach() as watch:
            kept = b"done\t\t\tok\t\t\n"
            self.expect_row(watch, kept)
            for bad in ("", "/", "/a", "a/", "a//b", "a!", "x" * 33, "a/" * 8 + "a", at_limit + "x"):
                self.report("clear", bad)
            self.write_child(OSC + b"state=clear:id=bad!" + ST,
                             OSC + b"state=clear:msg=/w==:id=" + at_limit.encode() + ST)
            self.fence()
            self.assertEqual(self.detail(1), at_limit.encode() + b"\t" + kept)
            self.report("clear", at_limit)
            self.expect_row(watch, kept)
            self.assertEqual(self.detail(1), EMPTY)

    def test_utf8_text_limits_and_display(self):
        title = "Sørøst · 東京 · مرحبا · e\u0301 · 👩🏽‍💻 · 🇳🇴"
        message = "  æøå\u202e安全\u2069\u200b → 🌍\u2028neste\u2029linje  "
        self.report("blocked", "job", title=title, msg=message)
        self.fence()
        with self.attach() as watch:
            row = f"blocked\t\t\t\t{title}\tæøå安全 → 🌍 neste linje\n".encode()
            self.expect_row(watch, row)
            self.assertEqual(self.detail(0), b"job\t" + row)
            for control in ("\0", "\t", "\x1b", "\x7f", "\u009b"):
                self.report("done", "job", title="safe", msg="text" + control)
            self.report("done", "job", title="界"*65)
            self.report("done", "job", msg="🙂"*513)
            self.report("done", "job", title="界"*64, msg="🙂"*512)
            self.expect_row(watch, ("done\t\t\t\t" + "界"*64 + "\t" + "🙂"*512 + "\n").encode())
            self.report("done", "job", title="a\u200db", msg="\u2066\u200d\u2069")
            self.expect_row(watch, b"done\t\t\t\tab\t\n")
        self.received(b"")

    def test_eviction_and_utf8_under_payload_pressure(self):
        from compare import usage
        before = usage(self.keeper.pid)
        msg = "a" * 510 + "🌍" + "z" * 1534  # 2,048 bytes, scalar straddles byte 512.
        for index in range(256):
            self.report("working", f"item/{index}", msg=msg)
        self.fence()
        print(f"keeper_footprint_bytes fresh={before} at_256_records={usage(self.keeper.pid)}", flush=True)
        full = b"working\t\t\t\t\t" + msg.encode() + b"\n"
        short = b"working\t\t\t\t\t" + b"a" * 510 + b"\n"
        self.assertEqual(self.detail(0), b"item/0\t" + full)
        self.assertEqual(self.detail(63), b"item/63\t" + full)
        self.assertEqual(self.detail(64), b"item/64\t" + short)
        self.assertEqual(self.detail(255), b"item/255\t" + short)
        with self.attach() as watch:
            self.expect_row(watch, short)
            self.report("blocked", "item/0", msg=msg)  # Refresh the oldest slot.
            blocked = full.replace(b"working", b"blocked", 1)
            self.expect_row(watch, blocked)
            self.report("idle", app="parent", msg=msg)  # Evicts item/1, root has reserved capacity.
            self.expect_row(watch, blocked.replace(b"\t\t\t\t\t", b"\t\t\tparent\t\t"))
            self.assertTrue(self.detail(0).startswith(b"item/2\t"))
            self.assertEqual(self.detail(255), b"\tidle\t\t\tparent\t\t" + msg.encode() + b"\n")
            self.report("clear", "item/0")
            self.expect_row(watch, short.replace(b"\t\t\t\t\t", b"\t\t\tparent\t\t"))
            self.report("working", "item/255", msg=msg)  # Freed overflow capacity is reusable.
            self.expect_row(watch, full.replace(b"\t\t\t\t\t", b"\t\t\tparent\t\t"))

    def test_bounded_reply_backpressure(self):
        self.write_child(BLOCKED)
        self.fence()
        # More reply bytes than the slave input queue can hold. The child
        # withholds reads while a new watcher takes the retained snapshot.
        probes = 200
        self.write_child((OSC + b"?" + BEL) * probes)
        with self.attach() as observer:
            self.expect_row(observer, ROW)
            self.received((CAPS + BEL) * probes)
            self.received(b"")
            self.write_child(OSC + b"state=clear" + ST)
            self.expect_row(observer, EMPTY)



def integration_child():
    """Drive a real host observer from a private directory, without typing into the PTY."""
    tty.setraw(0)
    # The driver writes fixed steps to this FIFO. An acknowledgement means
    # the keeper processed the reports through the following DA1 fence.
    with os.fdopen(os.open("status-steps", os.O_RDWR), "rb", buffering=0) as steps:
        label = base64.b64encode("Gjennomgå 東京 👩🏽‍💻".encode())
        updates = {
            b"blocked": [b"state=idle:app=fixture", b"state=blocked:kind=permission:id=build/check:msg=" + label],
            b"working": [b"state=working:id=build/check"],
            b"clear": [b"state=clear"],
        }
        phase = b"blocked"
        while phase in updates:
            for fields in updates[phase]:
                os.write(1, OSC + fields + ST)
            os.write(1, DA1)
            reply = bytearray()
            while len(reply) < len(DA1_REPLY):
                if not select.select([0], [], [], 8)[0]:
                    raise TimeoutError("missing integration fixture fence")
                reply.extend(os.read(0, len(DA1_REPLY) - len(reply)))
            if reply != DA1_REPLY:
                raise ValueError("unexpected fixture input")
            Path("status-phase.tmp").write_bytes(phase + b"\n")
            os.replace("status-phase.tmp", "status-phase")
            phase = steps.readline(16).rstrip(b"\n")
        if phase != b"exit":
            raise ValueError("unknown integration fixture step")


class HostFixture(unittest.TestCase):
    def test_integration_fixture_entry_point(self):
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="tm68-") as name:
            path = Path(name)
            os.mkfifo(path / "status-steps", 0o600)
            keeper = subprocess.Popen([Path(os.environ["EVIDENCE"]) / "zig-keeper"], cwd=path)
            try:
                deadline = time.monotonic() + 10
                while not (path / "status-phase").exists():
                    self.assertIsNone(keeper.poll())
                    if time.monotonic() >= deadline:
                        self.fail("integration fixture never reached the detached blocked phase")
                    time.sleep(.01)
                self.assertEqual((path / "status-phase").read_bytes(), b"blocked\n")
                with socket.socket(socket.AF_UNIX) as watch, (path / "status-steps").open("wb", buffering=0) as steps:
                    watch.settimeout(8)
                    watch.connect(str(path / "keeper.v1"))
                    watch.sendall(b"\x01W\x00\x00")
                    blocked = "blocked\tpermission\t\tfixture\t\tGjennomgå 東京 👩🏽‍💻\n".encode()
                    self.assertEqual(exact(watch, len(blocked)), blocked)
                    for phase, expected in ((b"working", b"working\t\t\tfixture\t\t\n"), (b"clear", EMPTY)):
                        steps.write(phase + b"\n")
                        self.assertEqual(exact(watch, len(expected)), expected)
                    steps.write(b"exit\n")
                    self.assertEqual(watch.recv(1), b"")
                self.assertEqual(keeper.wait(timeout=5), 0)
            finally:
                if keeper.poll() is None:
                    keeper.terminate()
                keeper.wait(timeout=5)


if __name__ == "__main__":
    if sys.argv[1:] == ["--child"]:
        scripted_child()
    elif sys.argv[1:] == ["--integration-child"]:
        integration_child()
    else:
        unittest.main(verbosity=2)
