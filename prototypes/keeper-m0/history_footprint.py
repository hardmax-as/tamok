"""Physical footprint before and after 12,000 rendered rows in disposable 120x40 shells."""
import fcntl
import json
import os
from pathlib import Path
import pty
import struct
import subprocess
import tempfile
import termios
from threading import Thread
import time
from unittest import TestCase

from compare import lib, verify_executable
from history_test import Session, rows
from relay import ZMX


def file_bytes(path, exclude=()):
    return sum(p.stat().st_blocks * 512 for p in path.rglob("*") if p.is_file() and p.name not in exclude)


def keeper_cost(root, payloads):
    fixture = TestCase()
    try:
        session = Session(fixture, root / "keeper")
        # These regular files belong to the workload.
        exclude = ("driver", "batch")
        idle = lib.footprint(session.process.pid)
        idle_disk = file_bytes(session.path, exclude)
        for batch in payloads:
            session.feed(batch)
        filled = lib.footprint(session.process.pid)
        disk = file_bytes(session.path, exclude)
        session.exit()
        return dict(idle=idle, filled=filled, disk=disk, idle_disk=idle_disk)
    finally:
        fixture.doCleanups()


def wait_for_file(path, process):
    deadline = time.monotonic() + 20
    while not path.exists():
        if process.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError(f"missing fixture checkpoint {path.name}")
        time.sleep(.01)


def drain(master):
    try:
        while os.read(master, 65536):
            pass
    except OSError:
        pass


def zmx_cost(root, payloads):
    sockets = root / "sockets"
    sockets.mkdir(mode=0o700)
    for index, batch in enumerate(payloads):
        (root / str(index)).write_bytes(batch)
    env = dict(PATH="/usr/bin:/bin", HOME=str(root), SHELL="/bin/bash", TERM="xterm-256color", ZMX_DIR=str(sockets))
    script = '''cd "$1" || exit 1
echo "$PPID" > daemon
while [ ! -e go ]; do sleep .05; done
cat 0 1 2 3
echo ready > done
while [ ! -e stop ]; do sleep .05; done'''
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        process = subprocess.Popen(
            [ZMX, "attach", "cost", "/bin/bash", "--noprofile", "--norc", "-c", script, "bash", str(root)],
            cwd=root, env=env, stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
    except BaseException:
        os.close(master)
        raise
    finally:
        os.close(slave)
    reader = Thread(target=drain, args=(master,), daemon=True)
    reader.start()
    try:
        wait_for_file(root / "daemon", process)
        pid = int((root / "daemon").read_text())
        verify_executable(pid, ZMX)
        idle = lib.footprint(pid)
        idle_disk = file_bytes(sockets)
        (root / "go").touch()
        wait_for_file(root / "done", process)
        time.sleep(.25)
        return dict(idle=idle, filled=lib.footprint(pid), disk=file_bytes(sockets), idle_disk=idle_disk)
    finally:
        (root / "go").touch()
        (root / "stop").touch()
        try:
            process.wait(timeout=12)
        finally:
            os.close(master)
            reader.join(timeout=1)


if __name__ == "__main__":
    payloads = [b"\n".join(rows("R", 3000)) + b"\n"] * 4
    with tempfile.TemporaryDirectory(dir="/private/tmp") as scratch:
        root = Path(scratch)
        print(json.dumps(dict(input_bytes=sum(map(len, payloads)), rows=12000,
                              keeper=keeper_cost(root, payloads), zmx=zmx_cost(root, payloads))))
