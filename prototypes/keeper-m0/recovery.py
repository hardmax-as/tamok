"""Native half of the recovery test. KeeperPairedTests owns the paired client."""
from contextlib import contextmanager
import ctypes
import hashlib
import json
import os
from pathlib import Path
import random
import signal
import socket
import struct
import subprocess
import sys
import time

from compare import EVIDENCE, lib, verify_executable
from shell_test import frame, receive, type_bytes
from status_test import exact


# Sourced by the original interactive Bash. Each input line advances one output
# burst and then blocks. The title terminator fences the last cursor movement.
PAINT = r"""
while read -r tick count row col; do
    [[ $tick != end ]] || exit 0
    if [[ $tick == split ]]; then
        printf '\033[2J\033[Hsplit-phase\033[7;'
        read -r continuation && [[ $continuation == resume ]] || exit 2
        printf '2Hjoined\033]2;joined\007'
        continue
    fi
    printf '%s %s %s %s\n' "$$" "$PPID" "$(stty size)" "$tick" > identity
    printf '\033[2J\033[H'
    for ((i=1; i<=count; i++)); do printf '\033[3;1H%064d' "$i"; done
    printf '\033[1;1Htick-%s!\033[4;1He\314\201 \347\225\214\033[%d;%dH\033]2;ack-%s\007' "$tick" "$row" "$col" "$tick"
done
"""


class Invariant(Exception):
    pass


def require(ok, invariant):
    if not ok:
        raise Invariant(invariant)


def logical(vt, size):
    grid = lib.screen_new(*size)
    try:
        lib.screen_write(grid, vt, len(vt))
        buf = ctypes.create_string_buffer(65536)
        length = lib.screen_text(grid, buf, len(buf))
        cursor = lib.screen_cursor(grid)
        require(length >= 0 and cursor >= 0, "bounded grid decode")
        return buf.raw[:length], cursor
    finally:
        lib.screen_free(grid)


class Recovery:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.size = (self.rng.randrange(82, 111), self.rng.randrange(24, 35))
        self.shell = Path("keepers/demo")
        self.shell.mkdir(mode=0o700)  # Exclusive creation inside keeperScratch().
        self.owner = None
        self.identity = None
        self.tick = 0
        self.trace = hashlib.sha256()
        self.step = "start"

    def attach(self, op, x=0, y=0, small_buffer=False):
        sock = socket.socket(socket.AF_UNIX)
        try:
            sock.settimeout(5)
            if small_buffer:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
            sock.connect(str(self.shell / "keeper.v1"))
            sock.sendall(frame(op, x, y))
            return sock
        except BaseException:
            sock.close()
            raise

    def control(self, resize=False):
        self.owner = self.attach("A")
        self.owner.sendall(frame("G"))
        if resize:
            self.owner.sendall(frame("R", *self.size))

    def paint(self, count=None):
        self.tick += 1
        cols, rows = self.size
        count = count or self.rng.randrange(3, 27)
        row, col = self.rng.randrange(6, rows), self.rng.randrange(2, cols)
        request = f"{self.tick} {count} {row} {col}"
        self.trace.update((request + "\n").encode())
        type_bytes(self.owner, (request + "\n").encode())
        stream = receive(self.owner, f"ack-{self.tick}\a".encode())
        # The healthy live stream provides an independent path through the PTY.
        # Each burst clears the grid, so earlier scrollback is immaterial here.
        end = f"\033[1;1Htick-{self.tick}!\033[3;1H{count:064d}\033[4;1He\u0301 界\033[{row};{col}H"
        self.expected = logical(end.encode(), self.size)
        require(logical(stream, self.size) == self.expected, "live grid/cursor")
        pid, ppid, height, width, tick = map(int, (self.shell / "identity").read_bytes().split())
        require((width, height) == self.size and tick == self.tick, "controller input and kernel size")
        verify_executable(pid, "/bin/bash")
        require(ppid == self.keeper.pid and self.identity in (None, pid), "original Bash child")
        self.identity = pid

    @contextmanager
    def preview(self):
        with self.attach("S") as reader:
            version, op, cols, rows, length = struct.unpack("!BcBBI", exact(reader, 8))
            require((version, op, cols, rows) == (1, b"S", *self.size), "v1 preview geometry")
            require(1 < length <= 65536, "bounded preview length")
            yield reader, length

    def snapshot(self, pending):
        reader, length = pending
        vt = exact(reader, length)
        require(not reader.recv(1), "one preview then EOF")
        return logical(vt, self.size)

    def drop(self):
        with self.preview() as (reader, _):
            exact(reader, 1)  # Leave inside the framed payload.
        self.paint()

    def slow(self):
        frozen = self.expected
        with self.preview() as pending:
            self.paint()
            with self.preview() as healthy:
                require(self.snapshot(healthy) == self.expected, "independent fresh reader")
            require(self.snapshot(pending) == frozen, "stalled reader frozen grid/cursor")

    def pressure(self):
        with self.attach("A", small_buffer=True) as stalled:
            exact(stalled, 1)
            # Pace bursts on the healthy controller's acknowledgments. Together
            # they exceed the stalled socket budget without flooding the controller.
            for _ in range(32):
                self.paint(48)
            receive(stalled)  # Require eviction/EOF without a client half-close.

    def split(self):
        with self.attach("A") as leaving:
            exact(leaving, 1)
            type_bytes(self.owner, b"split\n")
            for viewer in (self.owner, leaving):
                receive(viewer, b"split-phase\033[7;")
        type_bytes(self.owner, b"resume\n")
        receive(self.owner, b"joined\a")
        with self.preview() as reader:
            expected = logical(b"split-phase\033[7;2Hjoined", self.size)
            require(self.snapshot(reader) == expected, "detach inside split cursor movement")
        self.paint()

    def busy(self):
        with self.attach("A", 70, 20) as other:
            other.sendall(frame("R", 70, 20) + frame("G"))
            require(logical(receive(other), self.size) == self.expected, "busy controller refused")
        self.paint()

    def handoff(self):
        self.owner.shutdown(socket.SHUT_WR)
        receive(self.owner)
        self.owner.close()
        with self.preview() as detached:
            require(self.snapshot(detached) == self.expected, "controller detach retained state")
        self.control()
        self.paint()

    def paired(self, phase):
        self.step = phase
        self.trace.update(phase.encode())
        pending = Path("checkpoint.tmp")
        pending.write_text(f"tick-{self.tick}!")
        pending.replace(phase)
        response = Path(phase + ".json")
        deadline = time.monotonic() + 25
        while not response.exists():
            require(time.monotonic() < deadline, "paired preview deadline")
            time.sleep(.02)
        require(response.stat().st_size <= 512 * 1024, "paired frame bound")
        screen = json.loads(response.read_bytes())
        require(screen["sessionId"] == "keeper:demo", "paired session identity")
        require((screen["columns"], screen["rows"]) == self.size, "paired preview geometry")
        require(logical(screen["vt"].encode(), self.size) == self.expected, "paired grid/cursor")

    def run(self):
        (self.shell / "paint").write_text(PAINT)
        self.keeper = subprocess.Popen([EVIDENCE / "zig-keeper", "--shell"], cwd=self.shell,
                                       env={}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 10
            while not (self.shell / "keeper.v1").exists():
                require(self.keeper.poll() is None and time.monotonic() < deadline, "keeper startup")
                time.sleep(.02)
            self.control(resize=True)
            receive(self.owner, b"rosta$ ")
            type_bytes(self.owner, b"stty -echo; . ./paint\n")
            self.paint()
            self.paired("before")
            actions = [self.slow, self.drop, self.handoff, self.busy,
                       self.split, self.pressure, self.slow, self.drop]
            self.rng.shuffle(actions)
            for index, act in enumerate(actions):
                if index == 3:
                    self.paired("stop")  # Host exits before it releases this barrier.
                if index == 5:
                    self.paired("restart")
                self.step = act.__name__
                self.trace.update(self.step.encode())
                act()
                with self.preview() as fresh:
                    require(self.snapshot(fresh) == self.expected, "reattached grid/cursor")
            self.paired("live")
            self.step = "cleanup"
            type_bytes(self.owner, b"end\n")
            receive(self.owner)
            require(self.keeper.wait(timeout=5) == 0, "keeper reaped original child")
            require(not (self.shell / "keeper.v1").exists(), "endpoint released")
        finally:
            if self.owner:
                if self.keeper.poll() is None:
                    try:
                        type_bytes(self.owner, b"end\n")
                        self.keeper.wait(timeout=1)
                    except (OSError, subprocess.TimeoutExpired):
                        pass
                self.owner.close()
            if self.keeper.poll() is None:
                self.keeper.terminate()
                try:
                    self.keeper.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    self.keeper.kill()
                    self.keeper.wait(timeout=1)


def interrupted(*_):
    raise RuntimeError("fixture interrupted")


if __name__ == "__main__":
    seed = int(sys.argv[1])
    run = Recovery(seed)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGALRM, interrupted)
    signal.alarm(90)
    try:
        run.run()
    except Exception as exc:
        # Only locally authored invariant labels may enter the failure report.
        label = str(exc) if isinstance(exc, Invariant) else f"{run.step} completed ({type(exc).__name__})"
        sys.exit(f"FAIL seed={seed} phase={run.step} invariant={label} replay=prototypes/keeper-m0/recovery.sh {seed}")
    print(f"PASS seed={seed} bursts={run.tick} size={run.size[0]}x{run.size[1]} "
          f"schedule={run.trace.hexdigest()}", flush=True)
