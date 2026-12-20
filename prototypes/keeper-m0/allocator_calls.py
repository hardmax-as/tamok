"""Allocator and mapping calls of one disposable shell keeper: at start, per key, for output and for viewers.

Run with EVIDENCE holding a zig-keeper from `build.sh zig`. It measures two keepers: one as built,
and one started with the settings the host passes (KeeperStart.allocatorSettings). The counts come
from allocator_calls.c, inserted into the keeper with DYLD_INSERT_LIBRARIES, and the instructions
per key from proc_pid_rusage, so neither depends on how busy the machine is. Nothing typed or
printed here is kept.
"""
import ctypes
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import time

KEEPER = Path(os.environ["EVIDENCE"]).resolve() / "zig-keeper"
SOURCE = Path(__file__).resolve().parent / "allocator_calls.c"
NAMES = "malloc calloc realloc free aligned bytes upto256 upto1008 upto32k larger mmap munmap madvise".split()
# The same three as KeeperStart.allocatorSettings in the host.
HOST_SETTINGS = {"MallocMaxMagazines": "1", "MallocSpaceEfficient": "1", "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0"}
libproc = ctypes.CDLL("/usr/lib/libproc.dylib")


class Usage(ctypes.Structure):
    # rusage_info_v4: a UUID, then 35 counters. Instructions retired is the thirtieth.
    _fields_ = [("uuid", ctypes.c_uint8 * 16), ("counters", ctypes.c_uint64 * 35)]


def instructions(pid):
    usage = Usage()
    if libproc.proc_pid_rusage(pid, 4, ctypes.byref(usage)) != 0:
        raise RuntimeError("no usage for the keeper")
    return usage.counters[29]


def frame(kind, a=0, b=0):
    return bytes([1, ord(kind), a, b])


def read_until(viewer, marker, timeout=600):
    viewer.settimeout(timeout)
    tail, total = b"", 0
    while marker not in tail:
        data = viewer.recv(1 << 16)
        if not data:
            raise RuntimeError("the keeper closed the viewer")
        total += len(data)
        tail = (tail + data)[-256:]
    return total


def connect(path, request):
    viewer = socket.socket(socket.AF_UNIX)
    viewer.connect(str(path / "keeper.v1"))
    viewer.sendall(request)
    return viewer


def measure(settings, keys=2000, rows=60000):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="ac-") as directory:
        path = Path(directory)
        library, file = path / "allocator_calls.dylib", path / "counts"
        subprocess.run(["clang", "-O2", "-Wall", "-Wextra", "-Werror", "-dynamiclib", SOURCE, "-o", library], check=True)

        def counts():
            return dict(zip(NAMES, struct.unpack(f"<{len(NAMES)}Q", file.read_bytes()[:8 * len(NAMES)])))

        def show(stage, before, after, per=1):
            changed = " ".join(f"{name} {(after[name] - before[name]) / per:g}" for name in NAMES if after[name] != before[name])
            print(f"{stage:24s} {changed or 'no call'}", flush=True)

        keeper = subprocess.Popen([KEEPER, "--shell"], cwd=path, stdin=subprocess.DEVNULL,
                                  env={"HOME": directory, "DYLD_INSERT_LIBRARIES": str(library),
                                       "KEEPER_COUNT_FILE": str(file), **settings})
        try:
            deadline = time.monotonic() + 20
            while not (path / "keeper.v1").exists():
                if keeper.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("keeper did not listen")
                time.sleep(.01)
            time.sleep(1)
            started = counts()
            show("start", dict.fromkeys(NAMES, 0), started)
            viewer = connect(path, frame("A", 120, 40))
            viewer.settimeout(1)
            try:
                while viewer.recv(1 << 16):
                    pass
            except socket.timeout:
                pass
            viewer.sendall(frame("G"))

            def type_(text):
                for byte in text:
                    viewer.sendall(frame("I", byte))

            type_(b"echo ready-$((40+2))\n")
            read_until(viewer, b"ready-42")
            time.sleep(.5)
            attached = counts()
            show("attach and one command", started, attached)
            viewer.settimeout(5)
            retired = instructions(keeper.pid)
            for i in range(keys):
                # Ctrl-U empties the line before the terminal's line limit stops the echo.
                viewer.sendall(frame("I", 0x15 if i % 200 == 199 else ord("a")))
                viewer.recv(1 << 16)
            time.sleep(.3)
            typed = counts()
            show(f"per key, {keys} keys", attached, typed, keys)
            print(f"{'instructions per key':24s} {(instructions(keeper.pid) - retired) / keys:.0f}", flush=True)
            type_(b"\x15")
            type_(b"i=0; while [ $i -lt %d ]; do echo \"row $i the quick brown fox jumps over the lazy dog "
                  b"$((i*7919%%10007))\"; i=$((i+1)); done; echo done-$((40+3))\n" % rows)
            received = read_until(viewer, b"done-43")
            time.sleep(.5)
            printed = counts()
            show(f"{received} bytes of output", typed, printed)
            viewer.close()
            time.sleep(2)
            watch = connect(path, frame("W"))
            time.sleep(.5)
            connect(path, frame("S")).close()
            time.sleep(.5)
            viewer = connect(path, frame("A", 100, 30))
            time.sleep(.5)
            show("watch, preview, attach", printed, counts())
            viewer.sendall(frame("G"))
            type_(b"exit\n")
            try:
                keeper.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass
            viewer.close()
            watch.close()
        finally:
            if keeper.poll() is None:
                keeper.terminate()
                keeper.wait(timeout=5)


if __name__ == "__main__":
    for title, settings in (("as built", {}), ("with the host's settings", HOST_SETTINGS)):
        print(f"== {title}", flush=True)
        measure(settings, *(int(value) for value in sys.argv[1:3]))
