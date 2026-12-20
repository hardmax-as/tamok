"""Private peer of NativeManagedStartTests. Credentials travel once over an inherited pipe."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import re
import select
import signal
import socket
import struct
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "prototypes/keeper-m0"))
from compare import lib
from host_upgrade import stop, wait
from recovery import Invariant, interrupted, require, verify_executable
from shell_test import frame, receive


def start_host(stack, env, port):
    host = subprocess.Popen([os.environ["TAMOK_TEST_SIGNED_HOST"], "serve", "--port", str(port)],
                            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    stack.callback(stop, host)
    data = bytearray()

    def listening():
        require(host.poll() is None and len(data) < 8192, "private host startup")
        if select.select([host.stderr], [], [], .1)[0]:
            data.extend(os.read(host.stderr.fileno(), 1024))
        return re.search(rb"listening on http://127\.0\.0\.1:(\d+)\n", data)

    wait(listening, "private loopback listener", 35)
    return host, int(listening()[1])


def peer_pid(client):
    # Darwin SOL_LOCAL / LOCAL_PEERPID. Trust only the private binary used by this fixture.
    pid = struct.unpack("i", client.getsockopt(0, 2, 4))[0]
    verify_executable(pid, os.environ["TAMOK_TEST_START_KEEPER"])
    return pid


def check_shell(folder, cwd):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(4)
        client.connect(str(folder / "keeper.v1"))
        keeper = peer_pid(client)
        client.sendall(frame("S"))
        packet = receive(client)
    require(packet[:4] == frame("S", 120, 40) and b"rosta$" in packet[8:], "idle 120x40 shell")
    children = subprocess.check_output(["/usr/bin/pgrep", "-P", str(keeper)], timeout=10).split()
    require(len(children) == 1, "exactly one child")
    shell = int(children[0])
    verify_executable(shell, "/bin/bash")
    require(lib.cwd_matches(shell, os.fsencode(cwd.resolve())) == 1, "kernel shell cwd")
    return keeper, shell, (folder / "keeper.v1").stat().st_ino, packet


def cleanup_created(keepers):
    # Failure teardown must also work if a screen or shell-directory assertion failed.
    for endpoint in keepers.glob("s-*/keeper.v1"):
        with socket.socket(socket.AF_UNIX) as client:
            try:
                client.connect(str(endpoint))
            except (ConnectionRefusedError, FileNotFoundError):
                continue
            os.kill(peer_pid(client), signal.SIGTERM)


def run():
    data = Path("data").resolve()
    repo = Path("repo").resolve()
    work = Path("chosen worktree").resolve()
    keepers = Path("k").resolve()
    sibling = keepers / "idle"
    data.mkdir(mode=0o700)
    sibling.mkdir(mode=0o700, parents=True)
    (data / "config.json").write_text('{"hostName":"Shell fixture"}')
    env = {"HOME": str(data), "PATH": "/bin:/usr/bin", "TAMOK_DATA_DIR": str(data),
           "TAMOK_FIXTURE_PREVIEW_KEYCHAIN": str(data / "unavailable.keychain"),
           "TAMOK_KEEPER_ONLY_DIRECTORY": str(keepers), "TAMOK_KEEPER_ONLY_REPOSITORY": str(repo),
           "TAMOK_KEEPER_MANAGED_START": "1", "TAMOK_KEEPER_EXECUTABLE": os.environ["TAMOK_TEST_START_KEEPER"]}
    for args in [["init", str(repo)], ["-C", str(repo), "-c", "user.name=Fixture", "-c", "user.email=f@invalid",
                  "commit", "--allow-empty", "-m", "Fixture"], ["-C", str(repo), "worktree", "add", "-b", "chosen", str(work)]]:
        subprocess.run(["/usr/bin/git", *args], env=dict(env, GIT_CONFIG_NOSYSTEM="1"), stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=15, check=True)
    with ExitStack() as stack:
        idle = subprocess.Popen([env["TAMOK_KEEPER_EXECUTABLE"], "--shell"], cwd=sibling, env={},
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stack.callback(stop, idle)
        stack.callback(cleanup_created, keepers)
        host, port = start_host(stack, env, 0)
        original = check_shell(sibling, sibling)
        codes = []
        for _ in range(2):
            reply = subprocess.check_output([os.environ["TAMOK_TEST_SIGNED_HOST"], "pair"], env=env, timeout=12)
            codes.append(re.search(rb"^Pairing code: ([A-Z0-9]{4}-[A-Z0-9]{4}) ", reply)[1].decode())
        print(json.dumps(dict(port=port, codes=codes)), flush=True)
        os.close(sys.stdout.fileno())
        Path("ready").touch()
        wait(Path("cancelled").exists, "native cancelled", 60)
        audit = data / "audit.jsonl"
        require(list(keepers.iterdir()) == [sibling] and (not audit.exists() or audit.stat().st_size == 0), "cancelled sheet caused no writes")
        Path("cancel-ok").touch()
        wait(Path("quit").exists, "first native quit", 60)
        folders = list(keepers.glob("s-*"))
        require(len(folders) == 1, "single created endpoint")
        created = folders[0]
        identity = check_shell(created, work)
        records = list((keepers / ".starts").iterdir())
        require(len(records) == 1 and re.fullmatch(r"[0-9a-f]{64}", records[0].name) and
                created.name == "s-" + records[0].name[:24], "one reservation for the created shell")
        receipt = records[0].stat()
        require(receipt.st_size == 0 and receipt.st_mode & 0o777 == 0o600, "empty private reservation")
        require(os.getpgid(identity[0]) == identity[0] and os.getpgid(identity[0]) != os.getpgid(host.pid),
                "independent keeper process group")
        require(check_shell(sibling, sibling) == original, "idle sibling identity and snapshot")
        entries = [json.loads(row) for row in audit.read_bytes().splitlines()]
        devices = json.loads((data / "devices.json").read_bytes())["devices"]
        clients = {record["name"]: record["id"] for record in devices}
        require(set(clients) == {"Tamok Workspace", "Phone observer"} and len(set(clients.values())) == 2,
                "two distinct pairings")
        expected = ["requested", "ok"]
        require([e["result"] for e in entries] == expected and entries[1]["sessionId"] == "keeper:" + created.name and
                all(e["kind"] == "startSession" and e["byteCount"] == 0 and e["deviceId"] == clients["Tamok Workspace"]
                    for e in entries), "one authenticated start and no other writes")
        stop(host)
        replacement, _ = start_host(stack, env, port)
        Path("restarted").touch()
        wait(Path("reopened").exists, "reader reopened after host restart", 60)
        require(check_shell(created, work) == identity and check_shell(sibling, sibling) == original,
                "same shell, endpoint, geometry and snapshot after restart")
        os.kill(identity[1], signal.SIGHUP)
        wait(lambda: not created.exists(), "managed shell directory removed on shell exit")
        require(list((keepers / ".starts").iterdir()) == records and os.path.samestat(records[0].stat(), receipt),
                "reservation survives host replacement and shell exit")
        require(check_shell(sibling, sibling) == original and len(audit.read_bytes().splitlines()) == 2,
                "sibling unchanged and no observer writes")
        Path("exited").touch()
        wait(Path("observed").exists, "phone retired the exited shell", 60)
        print(f"host={host.pid}->{replacement.pid} keeper={identity[0]} shell={identity[1]} inode={identity[2]} "
              "cwd=worktree sibling=idle geometry=120x40 starts=1 send=0 resize=0 cleaned=1", file=sys.stderr)


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGALRM, interrupted)
    signal.alarm(200)
    try:
        run()
    except subprocess.TimeoutExpired as error:
        sys.exit(f"FAIL native start: timed out running {Path(error.cmd[0]).name}")
    except Exception as error:
        sys.exit(f"FAIL native start: {error if isinstance(error, Invariant) else type(error).__name__}")
