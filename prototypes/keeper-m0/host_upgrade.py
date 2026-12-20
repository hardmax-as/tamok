"""Native control and shell witnesses for KeeperPairedTests.pairedHostUpgrade."""
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

from recovery import Invariant, interrupted, logical, require, verify_executable
from shell_test import frame, receive, type_bytes


SIZE = (87, 26)
# Sourced by the original interactive Bash. There is no terminal input after setup.
WORKLOAD = r"""
set +m  # Keep Bash in the foreground group while sleep and mv run.
stty raw -echo min 0 time 0 || exit 2
trap 'touch resized' WINCH
identity() { printf '%s %s %s\n' "$$" "$PPID" "$(stty size)"; }
await_file() {
    for ((j=0; j<1200; j++)); do [[ -f $1 ]] && return; sleep .05; done
    exit 3
}
identity > before
printf '\033]7501;state=idle:app=fixture\007'
await_file ../../go
printf '\033[2J\033[HSTART\033]7501;state=working:app=fixture\007'
for ((i=0; i<200; i++)); do
    printf '\033[%d;%dH%03d' "$((2+i/10))" "$((1+4*(i%10)))" "$i"
    echo "$i" > progress.tmp && mv progress.tmp progress
    [[ -f ../../drain ]] || sleep .1
done
printf '\033[23;1HCOMPLETE\033]2;finished\007'
await_file ../../inspect
identity > after
dd bs=1 count=1 of=input 2>/dev/null || exit 5
[[ ! -s input && ! -e resized ]] || exit 4
exit 0
"""


def wait(check, label, seconds=25):
    deadline = time.monotonic() + seconds
    while not check():
        require(time.monotonic() < deadline, label)
        time.sleep(.025)


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=2)


def shell(stack, directory):
    directory.mkdir(mode=0o700, parents=True)
    (directory / "workload").write_text(WORKLOAD)
    keeper = subprocess.Popen([os.environ["TAMOK_TEST_KEEPER"], "--shell"], cwd=directory,
                              env={}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    stack.callback(stop, keeper)
    endpoint = directory / "keeper.v1"
    wait(endpoint.exists, "keeper startup", 8)
    reader = stack.enter_context(socket.socket(socket.AF_UNIX))
    reader.settimeout(8)
    reader.connect(str(endpoint))
    reader.sendall(frame("A") + frame("G") + frame("R", *SIZE))
    receive(reader, b"rosta$ ")
    type_bytes(reader, b". ./workload\n")
    wait(lambda: (directory / "before").exists() and (directory / "before").stat().st_size,
         "original Bash started")
    return keeper, reader


def run():
    live = Path("keepers/demo")
    control = Path("control/demo")
    with ExitStack() as stack:
        instance, controller = shell(stack, live)
        baseline, continuous = shell(stack, control)
        controller.close()  # The upgraded shell has no local controller from here.
        pid, parent, rows, cols = map(int, (live / "before").read_text().split())
        verify_executable(pid, "/bin/bash")
        require(parent == instance.pid and (cols, rows) == SIZE, "initial child and geometry")
        Path("ready").touch()
        wait(Path("offline").exists, "old host exited")
        progress = live / "progress"
        wait(progress.exists, "output started")
        offline = int(progress.read_text())
        wait(lambda: int(progress.read_text()) > offline, "shell advanced between hosts", 5)
        Path("advanced").touch()

        wait(Path("online").exists, "replacement read live output")
        reconnected = int(progress.read_text())
        require(offline < reconnected < 199, "replacement connected during output")
        Path("drain").touch()
        stream = receive(continuous, b"finished\a")
        reference = logical(stream, SIZE)
        expected = b"START" + b"".join(
            f"\033[{2+i//10};{1+4*(i%10)}H{i:03d}".encode() for i in range(200)
        ) + b"\033[23;1HCOMPLETE"
        require(reference == logical(expected, SIZE), "uninterrupted control completed all records")
        Path("final").write_text("COMPLETE")
        capture = Path("final.json")
        wait(capture.exists, "paired final capture")
        require(capture.stat().st_size <= 512 * 1024, "bounded JSON")
        screen = json.loads(capture.read_bytes())
        require(screen["sessionId"] == "keeper:demo", "paired session identity")
        require((screen["columns"], screen["rows"]) == SIZE, "paired geometry")
        vt = screen["vt"].encode()
        require(len(vt) <= 65536 and logical(vt, SIZE) == reference, "paired grid and cursor match control")
        Path("inspect").touch()
        for child, directory in ((instance, live), (baseline, control)):
            require(child.wait(timeout=5) == 0, "shell observed zero input and resizes")
            require((directory / "before").read_bytes() == (directory / "after").read_bytes(),
                    "original shell, parent and kernel geometry")
            require(not (directory / "keeper.v1").exists(), "keeper cleaned up")
        digest = hashlib.sha256(reference[0]).hexdigest()
        print(f"keeper={instance.pid} bash={pid} geometry={cols}x{rows} records=200 "
              f"offline_record={offline} online_record={reconnected} input=0 resize=0 grid_sha256={digest}", flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGALRM, interrupted)
    signal.alarm(85)
    try:
        run()
    except Exception as error:
        sys.exit(f"FAIL host upgrade: {error if isinstance(error, Invariant) else type(error).__name__}")
