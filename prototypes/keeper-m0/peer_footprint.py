"""Physical footprint of one managed shell as a verified peer watches it and then takes the keyboard.

Run with EVIDENCE holding screen.dylib and a fixture-keeper from `build.sh managed-fixture`. That
keeper accepts Apple's signed /usr/bin/nc in place of the host, so every check here succeeds.
"""
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

from compare import lib
from shell_test import frame, stop_process

KEEPER = Path(os.environ["EVIDENCE"]).resolve() / "fixture-keeper"


def connect(path, request, reply):
    """Start nc as the peer, send one request and time its expected reply in milliseconds."""
    client, relay = socket.socketpair()
    started = time.perf_counter()
    with relay:
        peer = subprocess.Popen(["/usr/bin/nc", "-U", path / "keeper.v1"], stdin=relay, stdout=relay)
    client.settimeout(8)
    client.sendall(request)
    received = client.recv(len(reply), socket.MSG_WAITALL)
    if received != reply:
        stop_process(peer)
        raise RuntimeError("the keeper did not accept the fixture peer")
    return client, peer, (time.perf_counter() - started) * 1000


def close(client, peer):
    client.close()
    stop_process(peer)


def measure():
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="tm145-") as directory:
        path = Path(directory)
        keeper = subprocess.Popen([KEEPER, "--managed-shell"], cwd=path, env={"HOME": "/dev/null"})
        try:
            deadline = time.monotonic() + 10
            while not (path / "keeper.v1").exists():
                if keeper.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("keeper did not listen")
                time.sleep(.01)
            time.sleep(1)
            footprint = {"started": lib.footprint(keeper.pid)}
            watch_reply = b"managed-keys-notify-v1\n"
            grant_reply = frame("G")
            watch = connect(path, frame("W", 1, 4), watch_reply)
            time.sleep(.5)
            footprint["watched"] = lib.footprint(keeper.pid)
            watches = []
            for _ in range(10):
                *pair, elapsed = connect(path, frame("W", 1, 4), watch_reply)
                watches.append(elapsed)
                close(*pair)
            time.sleep(.5)
            footprint["after_11_watches"] = lib.footprint(keeper.pid)
            *pair, first_grant = connect(path, frame("J"), grant_reply)
            close(*pair)
            time.sleep(.5)
            footprint["granted"] = lib.footprint(keeper.pid)
            grants = []
            for _ in range(10):
                *pair, elapsed = connect(path, frame("J"), grant_reply)
                grants.append(elapsed)
                close(*pair)
                time.sleep(.05)
            time.sleep(.5)
            footprint["after_11_grants"] = lib.footprint(keeper.pid)
            close(*watch[:2])
            # Every time includes starting nc.
            print(json.dumps(dict(footprint_bytes=footprint, first_watch_ms=watch[2],
                                  later_watch_ms_median=sorted(watches)[5], first_grant_ms=first_grant,
                                  later_grant_ms_median=sorted(grants)[5], load=os.getloadavg())))
        finally:
            stop_process(keeper)


if __name__ == "__main__":
    measure()
