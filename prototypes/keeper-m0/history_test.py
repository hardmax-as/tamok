"""Private, bounded local Bash fixtures for the v1 rendered history contract."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import ctypes
import errno
import fcntl
import os
from pathlib import Path
import random
import resource
import socket
import statistics
import subprocess
import tempfile
import time
import unittest

from shell_test import KEEPER, frame, lib, receive, stop_process, type_bytes

CHUNK = 32768
ROOT = "TAMOK_KEEPER_HISTORY_ROOT"
MARK = b"fixture-at-barrier"


class Session:
    def __init__(self, test, directory, history=None, file_limit=None, binary=KEEPER, budget=None):
        self.path = directory
        directory.mkdir(mode=0o700)
        self.env = {} if history is None else {ROOT: str(history)}
        if budget is not None:
            self.env["TAMOK_KEEPER_HISTORY_BYTES"] = str(budget)
        self.binary = binary
        self.round = 0

        def limit():
            resource.setrlimit(resource.RLIMIT_FSIZE, (file_limit, file_limit))

        self.process = subprocess.Popen(
            [self.binary, "--shell"], cwd=directory, env=self.env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, preexec_fn=limit if file_limit is not None else None)
        test.addCleanup(self.cleanup)
        self.wait_screen(b"rosta$ ")
        # The baseline live-attach socket has a short-write limit. Keep the
        # disposable Bash workload controllable even with a large VT snapshot.
        fifo = self.path / "control"
        os.mkfifo(fifo, 0o600)
        # Bash blocks in open(2) on the FIFO until a writer appears. A resize (SIGWINCH) that
        # lands before Bash returns from that open fails the redirection with EINTR, and the
        # loop never starts. Retry the open, and report readiness only once the reader is held.
        # Without job control, Bash 3.2 never prints "child setpgid ... Operation not permitted"
        # when a fast child execs first under load; that line would scroll an extra row.
        (self.path / "driver").write_text(
            'stty -echo\nset +m\nuntil { exec 3< control; } 2>/dev/null; do :; done\n'
            "printf '%s\\n' \"driver-$((6*7))-ready\"\n"
            'while IFS= read -r op <&3; do\n'
            '  case "$op" in render) cat batch;; finish) exit 0;; esac\n'
            'done\n')
        self.command(b". ./driver")
        deadline = time.monotonic() + 10
        while True:
            try:
                self.control = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
                break
            except OSError as e:
                if e.errno != errno.ENXIO or time.monotonic() >= deadline:
                    raise
                time.sleep(.01)
        test.addCleanup(os.close, self.control)
        self.wait_screen(b"driver-42-ready")

    def cleanup(self):
        stop_process(self.process)
        out, err = self.process.communicate(timeout=2)
        if out or err:
            raise AssertionError("keeper wrote to its output streams")

    def connect(self, op):
        sock = socket.socket(socket.AF_UNIX)
        try:
            sock.settimeout(3)
            sock.connect(str(self.path / "keeper.v1"))
            sock.sendall(frame(op))
            return sock
        except BaseException:
            sock.close()
            raise

    def wait_screen(self, marker, interval=.015, timeout=20):
        until = time.monotonic() + timeout
        while time.monotonic() < until and self.process.poll() is None:
            try:
                with closing(self.connect("S")) as sock:
                    if marker in receive(sock):
                        return
            except (FileNotFoundError, ConnectionRefusedError):
                pass
            time.sleep(interval)
        raise AssertionError("missing synthetic screen checkpoint")

    def command(self, data):
        with closing(self.connect("A")) as sock:
            receive(sock, b"rosta$ ")
            sock.sendall(frame("G"))
            type_bytes(sock, data + b"\n")
            sock.shutdown(socket.SHUT_WR)
            # The half-close is an input barrier. Drain the frozen screen and
            # any concurrent output, without persisting a transcript.
            total = 0
            while chunk := sock.recv(8192):
                total += len(chunk)
                if total > 384 * 1024:
                    raise AssertionError("fixture output cap")

    def feed(self, data, interval=.015):
        assert len(data) < 320 * 1024
        self.round += 1
        marker = MARK + str(self.round).encode()
        (self.path / "batch").write_bytes(data + marker + b"\n")
        started = time.monotonic_ns()
        os.write(self.control, b"render\n")
        self.wait_screen(marker, interval)
        return (time.monotonic_ns() - started) / 1e6

    def page(self, before=0):
        with closing(self.connect("H")) as sock:
            sock.sendall(before.to_bytes(8, "big"))
            packet = bytearray()
            while part := sock.recv(4096):
                packet.extend(part)
                assert len(packet) <= 65536
        if not packet:
            return None
        assert packet[:2] == b"\x01H" and packet[3] == 0
        assert int.from_bytes(packet[12:16], "big") == len(packet) - 16
        return int.from_bytes(packet[4:12], "big"), bytes(packet[16:])

    def read(self, success=True):
        result = subprocess.run([self.binary, "--read-history", str(self.process.pid)], env=self.env,
                                capture_output=True, timeout=5)
        assert not result.stderr and bool(result.returncode == 0) == success
        assert len(result.stdout) <= 4 * CHUNK
        return result.stdout

    def exit(self):
        os.write(self.control, b"finish\n")
        assert self.process.wait(timeout=5) == 0


def rows(prefix, n):
    return [f"{prefix}{i:05d}".encode() + b"x" * 94 for i in range(n)]


def prose(first, count):
    """Numbered rows of varied words, at most 90 cells wide. LZFSE packs them about three to one."""
    rng = random.Random(first)
    words = ["".join(rng.choice("etaoinshrdlucmfwypvbgkqjxz") for _ in range(rng.randint(2, 9))) for _ in range(600)]
    words += ["é", "界", "naïve", "→", "--flag", "0x1f", "src/main.zig:42"]
    lines = []
    for number in range(first, first + count):
        text = f"r{number:07d}"
        target = rng.randint(12, 86)
        while len(text) < target:
            text += " " + rng.choice(words)
        lines.append(text[:88].rstrip().encode())
    return lines


def payload(lines):
    # Forty padding rows move every numbered row off the 120 x 40 screen.
    return b"\x1bc" + b"\n".join(lines) + b"\n" * 41


class History(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir="/private/tmp", prefix="tm95-")
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        self.root = self.path / "store"
        self.root.mkdir(mode=0o700)

    def sizes(self):
        slots = sorted(self.root.iterdir())
        self.assertEqual(len(slots), 8)
        for slot in slots:
            self.assertEqual(slot.stat().st_mode & 0o777, 0o600)
        sizes = [slot.stat().st_size for slot in slots]
        self.assertLessEqual(max(sizes), CHUNK)
        return sizes

    def test_history_across_resize_and_alternate_screen(self):
        session = Session(self, self.path / "resize")
        expected = [f"row-{i:03}".encode() for i in range(90)]
        session.feed(b"\x1bc" + b"\n".join(expected) + b"\n")
        for width, height in [(100, 15), (120, 48)]:
            with closing(session.connect("A")) as owner:
                owner.sendall(frame("G") + frame("R", width, height))
                owner.shutdown(socket.SHUT_WR)
                receive(owner)
            before, page = session.page()
            self.assertEqual(before, 0)
            self.assertEqual([line for line in page.splitlines() if line.startswith(b"row-")], expected)
        session.feed(b"\x1b[?1049halternate-data\n")
        self.assertEqual(session.page(), (0, b""))
        with closing(session.connect("A")) as owner:
            owner.sendall(frame("G") + frame("R", 97, 20))
            owner.shutdown(socket.SHUT_WR)
            receive(owner)
        session.feed(b"\x1b[?1049l")
        _, restored = session.page()
        self.assertNotIn(b"alternate-data", restored)
        self.assertEqual([line for line in restored.splitlines() if line.startswith(b"row-")], expected)
        session.exit()

    def test_dense_rendered_row_matches_the_grid(self):
        row = (b"x" + "\U0001d167".encode() * 63) * 150
        grid = lib.screen_new(160, 40)
        try:
            lib.screen_write(grid, row, len(row))
            output = ctypes.create_string_buffer(len(row) + 128)
            n = lib.screen_text(grid, output, len(output))
            self.assertGreater(n, CHUNK)
            rendered = output.raw[:n].strip(b"\n")
        finally:
            lib.screen_free(grid)
        session = Session(self, self.path / "dense")
        with closing(session.connect("A")) as owner:
            owner.sendall(frame("G") + frame("R", 160, 40))
            owner.shutdown(socket.SHUT_WR)
            receive(owner)
        session.feed(payload([row]))
        before, text = session.page()
        while before:
            before, part = session.page(before)
            part.decode("utf-8")
            text = part + text
        self.assertTrue(rendered in text.splitlines(), "incomplete rendered grapheme row")
        session.exit()

    def test_invalid_budget_exits_before_starting_the_shell(self):
        for value in ["", "32K", "-32768", "32767", "67108865"]:
            with self.subTest(value=value):
                run = subprocess.run([KEEPER, "--shell"], cwd=self.path,
                                     env={"TAMOK_KEEPER_HISTORY_BYTES": value}, capture_output=True, timeout=2)
                self.assertEqual(run.returncode, 2)
                self.assertFalse((self.path / "keeper.v1").exists())

    def test_memory_pages_eviction_and_live_cursor(self):
        for name, budget in [("default", None), ("small", 32768)]:
            session = Session(self, self.path / name, budget=budget)
            numbered = rows("R", 1500)
            session.feed(payload(numbered))
            before, first = session.page()
            self.assertGreater(before, 0)
            session.feed(b"after-page\n")
            text = first
            cursor = before
            while cursor:
                cursor, part = session.page(cursor)
                text = part + text
            actual = [line for line in text.splitlines() if line.startswith(b"R")]
            self.assertEqual(actual, numbered[-len(actual):])
            if budget is None:
                self.assertEqual(actual, numbered)
            else:
                self.assertTrue(290 < len(actual) < 330)
                session.feed(payload(rows("S", 800)))
                self.assertIsNone(session.page(before))
            self.assertFalse(b"after-page" in text)
            session.exit()

    def archive(self, session):
        cursor, newest = session.page()
        parts = [newest]
        while cursor:
            cursor, part = session.page(cursor)
            parts.append(part)
        lines = b"".join(reversed(parts)).splitlines()
        return [line for line in lines if line[:1] == b"r" and line[1:8].isdigit() and line[8:9] == b" "]

    def test_packed_ring_keeps_every_row_through_eviction_and_reflow(self):
        """TAM-145: idle blocks are packed in place. Rows, budget and cursors stay as in a plain ring."""
        budget = 8 * 1024 * 1024
        session = Session(self, self.path / "packed", budget=budget)
        before = lib.footprint(session.process.pid)
        expected = prose(0, 190_000)
        self.assertGreater(sum(len(line) + 1 for line in expected), budget + 1024 * 1024)

        def render(lines, marker):
            with (session.path / "batch").open("wb") as batch:
                # The marker of the previous batch ends without a newline.
                batch.write(b"\n" + b"\n".join(lines) + b"\n" + b"live\n" * 47 + marker)
            os.write(session.control, b"render\n")
            session.wait_screen(marker, interval=.1, timeout=120)

        def packed():
            # The keeper packs once its PTY has been quiet, a block per turn of its event loop.
            # A plain ring would hold the whole budget in memory.
            deadline = time.monotonic() + 30
            while True:
                growth = lib.footprint(session.process.pid) - before
                if growth < budget * 5 // 8 or time.monotonic() > deadline:
                    return growth
                time.sleep(.05)

        render(expected, MARK)
        growth = packed()
        actual = self.archive(session)
        self.assertEqual(actual, expected[-len(actual):])
        retained = sum(len(line) + 1 for line in actual)
        # The budget counts plain bytes, as before. The oldest rows left to make room.
        self.assertTrue(budget - 4096 < retained <= budget, retained)
        self.assertLess(growth, budget * 5 // 8)
        print(f"packed_ring budget={budget} retained={retained} footprint_growth={growth}", flush=True)

        # A reflow takes back the newest rows and writes them again.
        for width, height in [(100, 15), (120, 48)]:
            with closing(session.connect("A")) as owner:
                owner.sendall(frame("G") + frame("R", width, height))
                owner.shutdown(socket.SHUT_WR)
                receive(owner)
            actual = self.archive(session)
            self.assertEqual(actual, expected[-len(actual):])
            self.assertGreater(sum(len(line) + 1 for line in actual), budget - 65536)

        # New rows wrap into blocks that were packed in the first pass. A cursor taken before
        # them returns the same page after its block has been packed.
        cursor, _ = session.page()
        older = session.page(cursor)
        expected += prose(len(expected), 60_000)
        render(expected[-60_000:], MARK + b"-again")
        self.assertLess(packed(), budget * 5 // 8)
        self.assertEqual(session.page(cursor), older)
        actual = self.archive(session)
        self.assertEqual(actual, expected[-len(actual):])
        self.assertTrue(budget - 4096 < sum(len(line) + 1 for line in actual) <= budget)
        session.exit()

    def test_blank_terminal_pages_go_back_after_a_rest(self):
        """TAM-145: pages the terminal has zeroed leave the footprint. The screen and the rows stay."""
        session = Session(self, self.path / "rested")
        before = lib.footprint(session.process.pid)
        expected = prose(0, 1500)
        # Unrested, the terminal holds two pages of 400 KiB after this many rows.
        limit = 720 * 1024

        def screen():
            with closing(session.connect("S")) as sock:
                return receive(sock)

        def rested():
            # Nothing connects meanwhile: a connection is an event, and the rest would start again.
            deadline = time.monotonic() + 20
            while True:
                growth = lib.footprint(session.process.pid) - before
                if growth < limit or time.monotonic() > deadline:
                    return growth
                time.sleep(.1)

        session.feed(b"\n".join(expected) + b"\n")
        shown = screen()
        held = lib.footprint(session.process.pid) - before
        growth = rested()
        self.assertLess(growth, limit)
        print(f"blank_pages held={held} rested={growth}", flush=True)
        self.assertEqual(screen(), shown)
        actual = self.archive(session)
        self.assertGreater(len(actual), 1400)
        self.assertEqual(actual, expected[:len(actual)])

        # Output after the rest writes into pages that were given back, and a reflow reads them.
        expected += prose(len(expected), 1500)
        session.feed(b"\n".join(expected[1500:]) + b"\n")
        self.assertLess(rested(), limit)
        for width, height in [(100, 15), (120, 40)]:
            with closing(session.connect("A")) as owner:
                owner.sendall(frame("G") + frame("R", width, height))
                owner.shutdown(socket.SHUT_WR)
                receive(owner)
            actual = self.archive(session)
            self.assertGreater(len(actual), 2900)
            self.assertEqual(actual, expected[:len(actual)])
        session.exit()

    def test_default_ring_retains_exactly_64_mib_after_eviction(self):
        session = Session(self, self.path / "full")
        capacity = 64 * 1024 * 1024
        oldest = b"O" * 63 + b"\n"
        row = b"R" * 63 + b"\n"
        block = row * 16384
        with (session.path / "batch").open("wb") as batch:
            batch.write(b"evict this row\n" + oldest + block[len(oldest):])
            for _ in range(63):
                batch.write(block)
            # The final 40 rows occupy the live grid. Every preceding row is archived.
            batch.write(b"live\n" * 39 + MARK)
        os.write(session.control, b"render\n")
        session.wait_screen(MARK, interval=.1, timeout=120)
        cursor, newest = session.page()
        archive, separator, screen = newest.partition(b"live\n")
        self.assertTrue(separator and MARK in screen)
        self.assertTrue(archive and archive == row * (len(archive) // len(row)))
        first = cursor + len(archive) - capacity
        self.assertGreater(first, 0)
        self.assertIsNone(session.page(first))
        self.assertEqual(session.page(first + len(oldest)), (0, oldest))
        session.exit()

    def test_spill_default_off_and_untrusted_roots(self):
        session = Session(self, self.path / "off")
        session.feed(payload(rows("D", 220)))
        self.assertFalse(session.read(False))
        session.exit()
        self.assertEqual(list(self.root.iterdir()), [])
        self.assertEqual(sorted(p.name for p in session.path.iterdir()), ["batch", "control", "driver"])

        link = self.path / "link"
        link.symlink_to(self.root, target_is_directory=True)
        for name, root in [("link", link), ("permissions", self.root), ("acl", self.root), ("occupied", self.root)]:
            if name == "permissions":
                root.chmod(0o750)
            if name == "acl":
                root.chmod(0o700)
                subprocess.run(["/bin/chmod", "+a", "everyone allow readattr", root], check=True)
            if name == "occupied":
                subprocess.run(["/bin/chmod", "-N", root], check=True)
                (root / "sentinel").write_bytes(b"unrelated")
            session = Session(self, self.path / ("shell-" + name), root)
            session.feed(payload(rows("D", 200)))
            session.exit()
        self.assertEqual(list(self.root.iterdir()), [self.root / "sentinel"])
        self.assertTrue((self.root / "sentinel").read_bytes() == b"unrelated")

    def test_rendered_rows_switches_and_rollover(self):
        s = Session(self, self.path / "unicode", self.root)
        words = rows("U", 300)
        cluster = "e\u0301\u0323界👩‍💻".encode()
        fixture = (b"\x1bc\x1b]2;private-title\x07\x1b]7501;state=working:app=historyfixture:msg=c2VjcmV0\x07"
                   + b"\x1b[31m" + cluster + b"\x1b[0m\n"
                   + b"discard-me\r\x1b[2Kvisible\n"
                   + b"x" * 119 + "界".encode() + b"\n"
                   + b"\x1b[?1049h" + b"other-screen\n" * 180 + b"\x1b[?1049l"
                   + b"\n".join(words) + b"\n" * 41)
        s.feed(fixture)
        with closing(s.connect("W")) as watch:
            status = receive(watch, b"\n")
            self.assertTrue(status.startswith(b"working\t") and b"historyfixture" in status)
        result = s.read()
        result.decode("utf-8")
        # This fixture fits in the first chunk. Inspect the actual payload
        # files too, including any bytes outside the published read cursor.
        self.assertTrue(b"".join(p.read_bytes() for p in sorted(self.root.iterdir())) == result)
        rendered = result.splitlines()
        self.assertTrue(cluster in rendered and b"visible" in rendered)
        self.assertTrue(b"x" * 119 in rendered and "界".encode() in rendered)
        for forbidden in [b"private-title", b"7501", b"historyfixture", b"secret", b"c2VjcmV0", b"discard-me", b"other-screen", b"\x1b"]:
            self.assertFalse(forbidden in result)
        self.assertTrue([r for r in rendered if r.startswith(b"U")] == words)
        print(f"normal_rows={len(words)} retained_bytes={len(result)}")
        s.exit()
        self.assertEqual(sum(self.sizes()), 0)

    def test_screen_progress_while_another_process_holds_store_lock(self):
        # This process owns the advisory lock. Each measurement starts a
        # fresh keeper, scrolls its primary screen, then times FIFO -> S grid.
        variants = {"off": KEEPER, "on": KEEPER}
        if baseline := os.environ.get("TAMOK_TEST_RETRY_BASELINE"):
            variants["retry"] = Path(baseline)
        samples = {name: [] for name in variants}
        lock = os.open(self.root, os.O_DIRECTORY | os.O_RDONLY)
        self.addCleanup(os.close, lock)
        for trial in range(5):
            order = list(variants) if trial % 2 == 0 else list(reversed(variants))
            for name in order:
                s = Session(self, self.path / f"{name}-{trial}",
                            None if name == "off" else self.root, binary=variants[name])
                s.feed(b"\x1bc" + b"warmup\n" * 48)
                before = s.read() if name != "off" else b""
                fcntl.flock(lock, fcntl.LOCK_EX)
                try:
                    samples[name].append(s.feed(b"step\n" * 12, interval=.002))
                finally:
                    fcntl.flock(lock, fcntl.LOCK_UN)
                if name == "on":
                    # No further PTY output. Idle retry must publish all 13
                    # newly scrolled warmup rows, preserving the prefix.
                    expected = before + b"warmup\n" * 13
                    deadline = time.monotonic() + 4
                    while s.read() != expected:
                        if time.monotonic() >= deadline:
                            self.fail("deferred batch did not commit intact after unlock")
                        time.sleep(.01)
                s.exit()
        for name, values in samples.items():
            print(f"held_lock_{name}_ms={[round(v, 2) for v in values]} "
                  f"median={statistics.median(values):.2f}")

    def test_memory_progress_when_optional_disk_queue_overflows(self):
        session = Session(self, self.path / "backlog", self.root)
        numbered = rows("Q", 1500)
        lock = os.open(self.root, os.O_DIRECTORY | os.O_RDONLY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            session.feed(payload(numbered))
            before, text = session.page()
            while before:
                before, part = session.page(before)
                text = part + text
            self.assertEqual([r for r in text.splitlines() if r.startswith(b"Q")], numbered)
        finally:
            os.close(lock)
        session.exit()

    def test_exact_capacity_and_one_more_row(self):
        a, b, c = [Session(self, self.path / name, self.root) for name in ("a", "b", "c")]
        # 127 bytes of rendered text in 64 cells, plus LF. The barrier's LF
        # scrolls the last text row off the 40-row screen.
        line = ("Z" + "é" * 63 + "\n").encode()
        full = line * 1024
        for s in (a, b):
            s.feed(b"\x1bc" + full + b"\n" * 38)
            self.assertTrue(s.read() == full)
        self.assertEqual(self.sizes(), [CHUNK] * 8)
        allocated = sum(p.stat().st_blocks * 512 for p in self.root.iterdir())
        c.feed(b"\x1bc" + b"\n" * 39)
        self.assertTrue(c.read() == b"\n")
        self.assertTrue(a.read() == full[CHUNK:] and b.read() == full)
        print(f"full_session_bytes={len(full)} full_root_bytes={CHUNK * 8} "
              f"allocated_payload_bytes={allocated} after_one_byte={sum(self.sizes())}")
        for s in (a, b, c):
            s.exit()
        self.assertEqual(sum(self.sizes()), 0)

    def test_eviction_concurrent_writers_crash_and_reclaim(self):
        a, b, c = [Session(self, self.path / name, self.root) for name in ("a", "b", "c")]
        originals = rows("A", 1600)
        a.feed(payload(originals))
        retained = [r for r in a.read().splitlines() if r.startswith(b"A")]
        self.assertGreater(len(retained), 128)
        self.assertLess(len(retained), len(originals))
        self.assertTrue(retained == originals[-len(retained):])
        first = sum(self.sizes())
        self.assertLessEqual(first, 4 * CHUNK)

        series = [rows("B", 1550), rows("C", 1550)]
        with ThreadPoolExecutor(2) as pool:
            # Keep each contended batch below the legacy store's 32 KiB
            # pending limit. A screen checkpoint precedes its idle flush.
            for start in range(0, len(series[0]), 200):
                batches = [data[start:start + 200] for data in series]
                jobs = [pool.submit(session.feed, payload(batch)) for session, batch in zip([b, c], batches)]
                for job in jobs:
                    job.result()
                deadline = time.monotonic() + 3
                for session, batch in zip([b, c], batches):
                    while batch[-1] not in session.read():
                        self.assertLess(time.monotonic(), deadline, "pending disk batch was not published")
                        time.sleep(.01)
                self.assertLessEqual(sum(self.sizes()), 8 * CHUNK)
        self.assertFalse(a.read())  # Every A chunk predates both other writers.
        for session, data in zip([b, c], series):
            lines = [r for r in session.read().splitlines() if r.startswith(data[0][:1])]
            self.assertTrue(lines and lines == data[-len(lines):])
        sizes = self.sizes()
        before = c.read()
        b.process.kill()
        b.process.wait(timeout=5)
        self.assertFalse(b.read(False))
        replacement = Session(self, self.path / "new", self.root)
        self.assertTrue(c.read() == before)
        reclaimed = sum(sizes) - sum(self.sizes())
        self.assertGreater(reclaimed, 0)
        a.exit()
        c.exit()
        replacement.exit()
        self.assertEqual(sum(self.sizes()), 0)
        print(f"session_bytes={first} concurrent_bytes={sum(sizes)} stale_bytes_reclaimed={reclaimed}")

    def test_replaced_paths_and_file_limit_keep_shell_live(self):
        s = Session(self, self.path / "limited", self.root, file_limit=1024)
        s.feed(payload([b"before-limit"] * 5))
        prefix = s.read()
        self.assertTrue(b"before-limit\n" in prefix)
        s.feed(payload([r[:32] for r in rows("L", 500)]))
        with closing(s.connect("A")) as viewer:
            viewer.shutdown(socket.SHUT_WR)
            self.assertTrue(b"L00499" in receive(viewer))
        self.assertEqual(sum(self.sizes()), 1024)
        retained = s.read()
        self.assertTrue(retained.startswith(prefix) and b"L00499" not in retained)
        s.exit()
        self.assertEqual(sum(self.sizes()), 0)
        print("RLIMIT_FSIZE=1024 shell_exit=0")

        for kind in ("regular", "symlink", "hardlink", "directory"):
            s = Session(self, self.path / kind, self.root)
            s.feed(payload(rows("R", 120)))
            sentinel = self.path / ("sentinel-" + kind)
            sentinel.write_bytes(b"other file")
            sentinel.chmod(0o600)
            target = self.root if kind == "directory" else sorted(self.root.iterdir())[0]
            moved = self.path / ("moved-" + kind)
            target.rename(moved)
            if kind == "directory":
                target.mkdir(mode=0o700)
            elif kind == "symlink":
                target.symlink_to(sentinel)
            elif kind == "hardlink":
                os.link(sentinel, target)
            else:
                target.write_bytes(b"other file")
                target.chmod(0o600)
            s.feed(payload(rows("R", 220)))
            self.assertFalse(s.read(False))
            s.exit()
            self.assertTrue(sentinel.read_bytes() == b"other file")
            if kind == "directory":
                target.rmdir()
            else:
                self.assertTrue(target.read_bytes() == b"other file")
                target.unlink()
            moved.rename(target)


if __name__ == "__main__":
    os.umask(0o077)
    unittest.main(verbosity=2)
