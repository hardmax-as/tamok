"""Disposable processes for the native app upgrade. stdout is a private pipe to the AX test."""
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import re
import select
import signal
import socket
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "prototypes/keeper-m0"))
from host_upgrade import SIZE, WORKLOAD, stop, wait
from recovery import Invariant, interrupted, logical, require, verify_executable
from shell_test import frame, receive, type_bytes


def child(stack, args, **kwargs):
    process = subprocess.Popen(args, **kwargs)
    stack.callback(stop, process)
    return process


def start_shell(stack, live):
    live.mkdir(mode=0o700, parents=True)
    (live / "workload").write_text(WORKLOAD)
    keeper = child(stack, [Path(os.environ["EVIDENCE"]) / "fixture-keeper", "--managed-shell"],
                   cwd=live, env={}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    endpoint = live / "keeper.v1"
    wait(endpoint.exists, "managed keeper startup")
    # Only the build.sh managed fixture grants Apple's nc control. Drop it before launching either app.
    with ExitStack() as setup:
        local, remote = socket.socketpair()
        setup.enter_context(local)
        with remote:
            nc = child(setup, ["/usr/bin/nc", "-U", endpoint], stdin=remote, stdout=remote)
        local.settimeout(5)
        local.sendall(frame("A") + frame("G") + frame("R", *SIZE))
        receive(local, b"rosta$ ")
        type_bytes(local, b". ./workload\n")
        wait(lambda: (live / "before").exists() and (live / "before").stat().st_size, "initial identity")
        stop(nc)

    observer = stack.enter_context(socket.socket(socket.AF_UNIX))
    observer.settimeout(8)
    observer.connect(str(endpoint))
    observer.sendall(frame("A"))
    receive(observer, b"./workload")
    return keeper, observer


def start_host(stack):
    data = Path("data").resolve()
    data.mkdir(mode=0o700)
    (data / "config.json").write_text('{"hostName":"Upgrade"}')
    env = {"TAMOK_DATA_DIR": str(data), "TAMOK_KEEPER_ONLY_DIRECTORY": str(Path("keepers").resolve()),
           "PATH": "/usr/bin:/bin", "HOME": str(data), "LOG_LEVEL": "critical"}
    binary = os.environ["TAMOK_UPGRADE_HOST"]
    def pairing_code():
        reply = subprocess.run([binary, "pair"], env=env, capture_output=True, timeout=6)
        code = re.search(rb"^Pairing code: ([A-Z0-9]{4}-[A-Z0-9]{4}) ", reply.stdout)
        require(reply.returncode == 0 and code, "private one-use code")
        return code[1].decode()

    codes = [pairing_code() for _ in range(2)]
    host = child(stack, [binary, "serve", "--port", "0"], env=env, stdout=subprocess.DEVNULL,
                 stderr=subprocess.PIPE)
    startup = bytearray()
    def port_announced():
        require(host.poll() is None and len(startup) < 8192, "disposable host startup")
        if select.select([host.stderr], [], [], .1)[0]:
            startup.extend(os.read(host.stderr.fileno(), 1024))
        return re.search(rb"listening on http://127\.0\.0\.1:(\d+)\n", startup)
    wait(port_announced, "disposable loopback listener", 10)
    port = int(re.search(rb"127\.0\.0\.1:(\d+)\n", startup)[1])
    print(json.dumps(dict(port=port, codes=codes)), flush=True)
    os.close(sys.stdout.fileno())
    Path("ready").touch()
    return host


def run():
    live = Path("keepers/demo")
    with ExitStack() as stack:
        keeper, observer = start_shell(stack, live)
        pid, parent, rows, cols = map(int, (live / "before").read_bytes().split())
        verify_executable(pid, "/bin/bash")
        require(parent == keeper.pid and (cols, rows) == SIZE, "Bash parent and kernel geometry")
        endpoint = (live / "keeper.v1").stat()
        host = start_host(stack)
        wait(Path("offline").exists, "old app quit", 60)
        def record():
            return int((live / "progress").read_bytes())
        offline = record()
        wait(lambda: record() >= offline + 3, "numbered output during app gap")
        gap = record()
        Path("advanced.tmp").write_text(str(gap))
        Path("advanced.tmp").rename("advanced")
        wait(Path("online").exists, "new native reader opened during output")
        online = record()
        require(offline < gap <= online < 199, "progress before, during and after gap")
        Path("drain").touch()

        stream = receive(observer, b"finished\a")
        records = b"".join(f"\033[{2+i//10};{1+4*(i%10)}H{i:03d}".encode() for i in range(200))
        observed = re.findall(rb"\x1b\[[0-9]+;[0-9]+H([0-9]{3})", stream)
        require(observed == [f"{i:03d}".encode() for i in range(200)] and records in stream,
                "observer received exactly 000..199 in sequence")
        reference = logical(b"\033[2J\033[HSTART" + records + b"\033[23;1HCOMPLETE", SIZE)
        require(logical(stream, SIZE) == reference, "uninterrupted observer grid and cursor")
        with socket.socket(socket.AF_UNIX) as snapshot:
            snapshot.settimeout(5)
            snapshot.connect(str(live / "keeper.v1"))
            snapshot.sendall(frame("S"))
            packet = receive(snapshot)
        require(packet[:4] == frame("S", *SIZE) and int.from_bytes(packet[4:8], "big") == len(packet)-8
                and logical(packet[8:], SIZE) == reference, "keeper final screen, cursor and dimensions")
        # Publish only the bounded synthetic preview after validating its entire grid and cursor.
        Path("reference.tmp").write_bytes(packet[8:])
        Path("reference.tmp").rename("final.vt")
        wait(Path("read").exists, "new app verified final screen and quit")
        verify_executable(pid, "/bin/bash")
        require(keeper.poll() is None and os.path.samestat(endpoint, (live / "keeper.v1").stat()),
                "original managed keeper endpoint after both readers")
        audit = Path("data/audit.jsonl")
        require(host.poll() is None and (not audit.exists() or audit.stat().st_size == 0), "no client writes")
        devices = json.loads(Path("data/devices.json").read_bytes())["devices"]
        expected_pairs = 1 if os.environ["TAMOK_UPGRADE_REMEMBER"] == "1" else 2
        require(len({device["id"] for device in devices}) == len(devices) == expected_pairs,
                "count of distinct paired clients")
        Path("inspect").touch()
        require(keeper.wait(timeout=8) == 0 and (live / "input").read_bytes() == b""
                and not (live / "resized").exists(), "shell input and resize witness")
        require((live / "before").read_bytes() == (live / "after").read_bytes(), "same shell, parent and PTY")
        print(f"keeper={keeper.pid} bash={pid} host={host.pid} inode={endpoint.st_ino} geometry={cols}x{rows} "
              f"offline={offline} gap={gap} online={online} pairings={expected_pairs} records=200 input=0 resize=0 audit=0 "
              f"grid_sha256={hashlib.sha256(reference[0]).hexdigest()}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGALRM, interrupted)
    signal.alarm(95)
    try:
        run()
    except Exception as error:
        sys.exit(f"FAIL native shell: {error if isinstance(error, Invariant) else type(error).__name__}")
