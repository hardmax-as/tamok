"""Run one disposable, bounded comparison. stdout contains measurements only."""
import argparse
import ctypes as C
import itertools
import json
import math
import re
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile
import time

from relay import CLIENTS, ZMX_MODES, environment, shpool, tool, zellij, zmx_binary

# Keepers serve the relay over their own socket; every other mode attaches its client in a PTY.
KEEPERS = ("swift", "zig")
# Modes whose replay and resize behaviour the preflight requires. The other multiplexers differ by
# design (no replay, single client, smallest-client sizing), so they skip it and only run the echo.
STRICT = KEEPERS + ZMX_MODES
MODES = KEEPERS + tuple(CLIENTS)
# Ends a multiplexer's session in the given directory. dtach and abduco end with their only child.
STOP = {
    "tmux": lambda here: [tool("tmux"), "-S", os.path.join(here, "tmux.sock"), "kill-server"],
    "screen": lambda here: [tool("screen"), "-S", "fixture", "-X", "quit"],
    "shpool": lambda here: [*shpool(here), "kill", "fixture"],
    "zellij": lambda here: [*zellij(here), "kill-session", "fixture"],
}
# The pause before each key. "sleep" is the published method. A virtual Mac oversleeps a 25 ms
# time.sleep by up to 160 ms, so the hosted runner spins instead and keeps the 25 ms interval.
PACING = os.environ.get("M0_PACING", "sleep")


def pause(seconds):
    if PACING != "spin":
        time.sleep(seconds)
        return
    end = time.perf_counter() + seconds
    while time.perf_counter() < end:
        pass
ECHOES = (b"<a>", b"<b>")
ESCAPE = re.compile(rb"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|P[^\x1b]*\x1b\\|[()][0-9A-Za-z]|[=>78DEHMc])")

ROOT = Path(__file__).resolve().parent
EVIDENCE = Path(os.environ["EVIDENCE"]).resolve()
lib = C.CDLL(str(EVIDENCE / "screen.dylib"))
ptr = C.c_void_p
lib.screen_new.argtypes = [C.c_uint, C.c_uint]
lib.screen_new.restype = ptr
lib.screen_cursor.argtypes = [ptr]
lib.screen_free.argtypes = [ptr]
lib.screen_write.argtypes = [ptr, ptr, C.c_size_t]
lib.screen_resize.argtypes = [ptr, C.c_uint, C.c_uint]
lib.screen_text.argtypes = [ptr, ptr, C.c_size_t]
lib.footprint.argtypes = [C.c_int]
lib.footprint.restype = C.c_uint64
proc = C.CDLL("/usr/lib/libproc.dylib")
proc.proc_pidpath.argtypes = [C.c_int, ptr, C.c_uint32]


def verify_executable(pid, executable):
    path = C.create_string_buffer(4096)
    if proc.proc_pidpath(pid, path, len(path)) <= 0 or not os.path.samefile(path.value, executable):
        raise RuntimeError("fixture process identity mismatch")


def executable(pid):
    path = C.create_string_buffer(4096)
    return path.value.decode() if proc.proc_pidpath(pid, path, len(path)) > 0 else None


def parent_of(pid):
    out = subprocess.run(["/bin/ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True)
    return int(out.stdout.strip())


def emit(**data):
    print(json.dumps(data), flush=True)


def usage(pid):
    n = lib.footprint(pid)
    if not n:
        raise RuntimeError("physical footprint unavailable")
    return n


def settled(pid):
    """Footprint once it has not fallen for a second. A keeper packs its history after a burst."""
    low = usage(pid)
    since = time.monotonic()
    while time.monotonic() - since < 1:
        time.sleep(.1)
        now = usage(pid)
        if now < low:
            low, since = now, time.monotonic()
    return usage(pid)


def wait_file(path):
    deadline = time.monotonic() + 60
    while not path.exists():
        if time.monotonic() > deadline:
            raise TimeoutError("child did not reach fixture barrier")
        time.sleep(.02)


class Viewer:
    def __init__(self, session, cols=120, rows=40):
        self.mode = session.mode
        self.sock, child = socket.socketpair()
        self.sock.settimeout(60)
        self.proc = subprocess.Popen([sys.executable, ROOT / "relay.py", session.mode,
                                      str(child.fileno()), str(cols), str(rows)],
                                     cwd=session.path, pass_fds=[child.fileno()])
        child.close()
        session.viewers.append(self)
        self.cli, = struct.unpack("!I", self.sock.recv(4, socket.MSG_WAITALL))
        # Compare the logical session grid. A smaller viewport pans over this grid.
        self.grid = lib.screen_new(120, 40)
        self.buf = C.create_string_buffer(65536)

    def confirm_ready(self, session):
        if session.mode in KEEPERS:
            self.until(b"READY")
            return
        # The zmx CLI can miss output produced before its first client attaches.
        # Request a fresh reply after the shell has entered fixture mode.
        try:
            wait_file(session.path / "identities")
        except TimeoutError:
            self.dump()
            raise
        self.key("D")
        self.until(b" END")

    def dump(self):
        """Writes what the client shows to stderr, for a fixture that never started."""
        while select.select([self.sock], [], [], .2)[0]:
            data = self.sock.recv(8192)
            if not data:
                break
            lib.screen_write(self.grid, data, len(data))
        sys.stderr.write(f"{self.mode} client screen:\n{self.text().decode(errors='replace').rstrip()}\n")

    def command(self, op, x=0, y=0):
        self.sock.sendall(bytes([1, ord(op), x, y]))

    def key(self, key):
        self.command("K", ord(key))

    def text(self):
        n = lib.screen_text(self.grid, self.buf, len(self.buf))
        assert n >= 0
        return self.buf.raw[:n]

    def markers(self):
        joined = self.text().replace(b"\n", b"")
        last = max((joined.rfind(m), m) for m in ECHOES)
        return sum(joined.count(m) for m in ECHOES), last[1] if last[0] >= 0 else None

    def until(self, marker, timeout=60, byte_limit=262144):
        deadline = time.monotonic() + timeout
        before = self.markers() if self.mode not in STRICT and marker in ECHOES else None
        observed = b""
        total = 0
        while time.monotonic() < deadline:
            if not select.select([self.sock], [], [], max(0, deadline-time.monotonic()))[0]:
                break
            chunk = self.sock.recv(8192)
            received = time.perf_counter_ns()
            if not chunk:
                raise RuntimeError("viewer disconnected")
            lib.screen_write(self.grid, chunk, len(chunk))
            parsed = time.perf_counter_ns()
            total += len(chunk)
            if total > byte_limit:
                raise RuntimeError("fixture output cap")
            if self.mode in STRICT:
                observed = observed[-len(marker):] + chunk
                if marker in observed:
                    return received
            elif marker in ECHOES:
                # A redrawing multiplexer may resend older markers, so the grid decides: one more
                # marker than when the key was sent, and the newest is this key's.
                count, newest = self.markers()
                if count > before[0] and newest == marker:
                    self.parsed = parsed
                    return received
            else:
                # Cursor and style sequences interleave with the text, and a cursor move may stand
                # in for a space. Only output since this call counts.
                observed += chunk
                if marker.strip() in ESCAPE.sub(b"", observed):
                    return received
        raise TimeoutError("expected fixed fixture checkpoint " + repr(marker))

    def snapshot(self):
        # A restore can put cursor/mode sequences after the text checkpoint.
        # The fixture is quiescent here. Drain bounded trailing snapshot bytes.
        remaining = 65536
        while select.select([self.sock], [], [], .1)[0]:
            data = self.sock.recv(min(remaining, 8192))
            if not data:
                raise RuntimeError("incomplete snapshot")
            lib.screen_write(self.grid, data, len(data))
            remaining -= len(data)
            if remaining == 0:
                raise RuntimeError("snapshot cap")
        cursor = lib.screen_cursor(self.grid)
        assert cursor >= 0
        return self.text(), cursor

    def resized(self):
        """Reads the repaint a keeper sends when a resize has settled: it shows earlier replies again."""
        time.sleep(.2)
        self.snapshot()

    def close(self):
        self.sock.close()
        self.proc.wait(timeout=30)
        if getattr(self, "grid", None):
            lib.screen_free(self.grid)
            self.grid = None


class Session:
    def __init__(self, mode):
        self.mode = mode
        self.tmp = tempfile.TemporaryDirectory(dir="/tmp", prefix="tm0-")
        self.path = Path(self.tmp.name)
        self.viewers = []
        self.proc = None
        if mode in KEEPERS:
            self.proc = subprocess.Popen([EVIDENCE / (mode + "-keeper")], cwd=self.path)
            for _ in range(500):
                if (self.path / "keeper.v1").exists():
                    break
                assert self.proc.poll() is None
                time.sleep(.01)
            assert (self.path / "keeper.v1").stat().st_mode & 0o777 == 0o600

    def identity(self):
        with (self.path / "identities").open("rb") as record:
            data = record.read(64)
        if len(data) == 64:
            raise ValueError("invalid fixture identities")
        child, parent = map(int, data.split())
        verify_executable(child, "/bin/bash")
        if self.proc:
            if parent != self.proc.pid:
                raise RuntimeError("unexpected fixture parent")
        elif self.mode in ZMX_MODES:
            verify_executable(parent, zmx_binary(self.mode))
        else:
            self.intermediates = []
            if self.mode == "screen" and executable(parent) == "/usr/bin/login":
                # macOS's own screen starts each window through login(1).
                self.intermediates = [parent]
                parent = parent_of(parent)
            verify_executable(parent, tool(self.mode))
        return child, parent

    def close(self):
        for viewer in self.viewers:
            if viewer.sock.fileno() >= 0:
                viewer.close()
        if self.proc:
            try:
                self.proc.wait(timeout=1)
            except subprocess.TimeoutExpired:
                self.proc.terminate()
                self.proc.wait(timeout=4)
        elif self.mode in ZMX_MODES:
            # Fixed name, unique cwd and empty environment; cannot reach ambient sessions.
            subprocess.run([zmx_binary(self.mode), "kill", "fixture"], cwd=self.path, timeout=4,
                           env={"ZMX_DIR": str(self.path), "HOME": str(self.path)},
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        else:
            self.stop()
        self.tmp.cleanup()

    def stop_strays(self):
        for sig in (15, 9):
            pids = stray_pids(self.path)
            for pid in pids:
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
            if not pids:
                return
            time.sleep(.5)

    def stop(self):
        """Ends this session's server through its private socket, then any fixture process left."""
        if self.mode in STOP:
            subprocess.run(STOP[self.mode](str(self.path)), cwd=self.path, timeout=10,
                           env=environment(self.mode, str(self.path)),
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.stop_strays()
        try:
            child, parent = (int(n) for n in (self.path / "identities").read_text().split())
        except (OSError, ValueError):
            return
        holders = [(pid, "/usr/bin/login") for pid in getattr(self, "intermediates", [])]
        if holders and executable(parent) == "/usr/bin/login":
            try:
                parent = parent_of(parent)
            except ValueError:
                pass  # login exited between the two reads
        for pid, path in [(child, "/bin/bash"), *holders, (parent, tool(self.mode))]:
            for sig in (15, 9):
                try:
                    verify_executable(pid, path)
                except (RuntimeError, OSError):
                    break  # gone, or the pid now names another program
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    break
                time.sleep(.5)


def stray_pids(directory):
    """Processes whose command line names this session's private directory: only this harness
    starts those, for example a server whose session never became usable."""
    names = {str(directory), os.path.realpath(directory)}
    out = subprocess.run(["/bin/ps", "-axo", "pid=,command="], capture_output=True, text=True).stdout
    return [int(line.split()[0]) for line in out.splitlines()
            if any(name in line for name in names) and int(line.split()[0]) != os.getpid()]


def preflight(mode, session, first, identity):
    """Replay across a detach, a second observer and resize authority. Returns the attached viewer."""
    # An uninterrupted run provides the independent reference for this backend.
    first.key("F")
    first.until(b"DONE")
    reference, cursor = first.snapshot()
    for marker in (b"BEGIN", b"frame 19", b"DONE", "界".encode()):
        assert marker in reference
    (session.path / "pause").touch()
    first.key("F")
    first.until(b"BEGIN")
    first.close()
    (session.path / "continue").touch()
    wait_file(session.path / "finished")
    one = Viewer(session)
    one.until(b"DONE")
    restored_text, restored_cursor = one.snapshot()
    restored = restored_text == reference and restored_cursor == cursor
    one.command("G")
    # Ask Bash for the next size before attaching the observer: a later key
    # from the original zmx client could reclaim leadership and hide a resize.
    measure = session.path / "measure"
    measure.touch()
    one.key("D")
    wait_file(session.path / "armed")
    two = Viewer(session, 80, 24)
    two.until(b"DONE")
    observer_text, observer_cursor = two.snapshot()
    second = observer_text == reference and observer_cursor == cursor
    two.command("R", 79, 23)
    time.sleep(.1)
    measure.unlink()
    one.until(b" END")
    two.until(b" END")
    retained = b"SIZE 40 120 END" in one.text()
    one.command("R", 100, 32)
    one.resized()
    one.key("D")
    one.until(b" END")
    controlled = b"SIZE 32 100 END" in one.text()
    one.command("R", 120, 40)
    one.resized()
    two.close()
    one.key("D")
    one.until(b" END")
    assert session.identity() == identity
    assert (b"PID %d SIZE 40 120 END" % identity[0]) in one.text().splitlines()[-1]
    emit(mode=mode, reattach=restored, observer_screen=second,
         observer_resize_ignored=retained, controller_resize=controlled)
    if not (restored and second and retained and controlled):
        raise RuntimeError("replay or resize preflight failed")
    return one


def exercise(mode, count, save_samples=True, after_output=0):
    session = Session(mode)
    try:
        first = Viewer(session)
        first.confirm_ready(session)
        identity = session.identity()
        if mode in STRICT:
            one = preflight(mode, session, first, identity)
        else:
            one = first
            emit(mode=mode, preflight="skipped")
        if count > 4:
            for key in "abab":
                one.key(key)
                one.until(("<" + key + ">").encode())
        if after_output:
            # The keys then arrive while the session holder tidies up after a burst of output.
            marker = history_batch(session, history_source(), after_output)
            one.key("S")
            wait_file(session.path / "history-armed")
            # A viewer that falls behind the burst is detached, so attach again after it.
            one.close()
            (session.path / "history-go").touch()
            wait_file(session.path / "history-done")
            one = Viewer(session)
            one.until(marker, byte_limit=128 * 1024 * 1024)
        samples = {"pty_echo_ms": [], "headless_echo_ms": []}
        load_start = os.getloadavg()
        started = time.time()
        dispatch_offsets = []
        clock_origin = time.perf_counter_ns()
        for i in range(count):
            pause(.025)
            key = "ab"[i % 2]
            start = time.perf_counter_ns()
            one.key(key)
            received = one.until(("<" + key + ">").encode(), timeout=8)
            parsed = time.perf_counter_ns() if mode in STRICT else one.parsed
            dispatch_offsets.append((start - clock_origin) / 1e6)
            samples["pty_echo_ms"].append((received - start) / 1e6)
            samples["headless_echo_ms"].append((parsed - start) / 1e6)
        if save_samples:
            (EVIDENCE / f"{mode}-{count}-rtt.json").write_text(
                json.dumps(dict(samples, dispatch_offset_ms=dispatch_offsets)))
        summaries = {}
        for endpoint, values in samples.items():
            ordered = sorted(values)
            summaries[endpoint] = [ordered[math.ceil(q * count)-1] for q in (.95, .99)]
        emit(mode=mode, samples=count, interval_ms=25, pacing=PACING, p95_p99=summaries,
             after_output_mib=after_output, load_start=load_start, load_end=os.getloadavg(),
             started=started, ended=time.time())
        one.key("Q")
    finally:
        session.close()


def history_rows(path):
    """Rows of a text file as a child prints them: no control bytes, at most 120 bytes, CRLF."""
    table = bytes(range(32)) + b"\x7f"
    rows = [line.replace(b"\t", b" ").translate(None, table)[:120] + b"\r\n" for line in path.read_bytes().split(b"\n")]
    if sum(map(len, rows)) < 1024 * 1024:
        raise SystemExit("M0_HISTORY_TEXT needs at least 1 MiB of text")
    return rows


def history_source():
    # Each 64-byte row fits the 120-column grid. ONLCR is off during cat.
    row = b"x" * 62 + b"\r\n"
    # M0_HISTORY_TEXT names a text file whose rows replace the repeated row. A ring that packs
    # its history stores one repeated row in almost nothing, which no real session prints.
    text = os.environ.get("M0_HISTORY_TEXT")
    return itertools.cycle(history_rows(Path(text)) if text else [row])


def history_batch(session, rows, count):
    """Leave `count` MiB for the fixture's S key to print. Returns the marker in its last row."""
    marker = f"history-end-{count}".encode()
    last = marker.ljust(62, b"x") + b"\r\n"
    with (session.path / "history-batch").open("wb") as batch:
        room = count * 1024 * 1024 - len(last)
        while room > 0:
            line = next(rows)[-room:]
            batch.write(line)
            room -= len(line)
        batch.write(last)
    return marker


def history_memory(mode):
    """Sample the same detached daemon at zero, one and 64 MiB of child output."""
    session = Session(mode)
    try:
        viewer = Viewer(session)
        viewer.confirm_ready(session)
        _, pid = session.identity()
        viewer.close()
        samples = [usage(pid)]
        seconds = []
        text = os.environ.get("M0_HISTORY_TEXT")
        rows = history_source()
        checkpoint = b"READY"
        # A reattach can replay the entire fixture, including terminal escapes.
        replay_limit = 128 * 1024 * 1024
        for count in (1, 63):
            marker = history_batch(session, rows, count)
            viewer = Viewer(session)
            viewer.until(checkpoint, byte_limit=replay_limit)
            viewer.key("S")
            wait_file(session.path / "history-armed")
            viewer.close()
            started = time.monotonic()
            (session.path / "history-go").touch()
            wait_file(session.path / "history-done")
            # Seeing the last row on reattach confirms the server consumed the batch.
            viewer = Viewer(session)
            viewer.until(marker, byte_limit=replay_limit)
            viewer.close()
            seconds.append(round(time.monotonic() - started, 3))
            samples.append(settled(pid))
            checkpoint = marker
            for name in ("history-armed", "history-go", "history-done"):
                (session.path / name).unlink()
        emit(mode=mode, child_output_mib=[0, 1, 64], detached_daemon_bytes=samples,
             history_text=Path(text).name if text else None, batch_seconds=seconds, load=os.getloadavg())
    finally:
        session.close()


def memory(mode, attached):
    # Both waits are 300 s for published numbers; M0_SETTLE shortens them for a harness check only.
    settle = int(os.environ.get("M0_SETTLE", "300"))
    # One warm viewer process owns all three connections in this configuration.
    warm = lib.screen_new(120, 40)
    lib.screen_free(warm)
    time.sleep(settle)
    baseline = usage(os.getpid())
    load_start = os.getloadavg()
    sessions = []
    live = []
    try:
        for _ in range(3):
            session = Session(mode)
            sessions.append(session)
            if attached or mode in CLIENTS:
                viewer = Viewer(session)
                viewer.confirm_ready(session)
                if attached:
                    live.append(viewer)
                else:
                    viewer.close()
            wait_file(session.path / "identities")
        time.sleep(settle)
        ui = usage(os.getpid())
        children, parents = zip(*(s.identity() for s in sessions))
        keepers = [usage(s.proc.pid) for s in sessions if s.proc]
        hosts = [usage(v.proc.pid) for v in live]
        servers = [usage(pid) for pid in parents] if mode in CLIENTS else []
        # login(1) runs as root, so its footprint may be unreadable (null).
        intermediates = [lib.footprint(pid) or None for s in sessions for pid in getattr(s, "intermediates", [])]
        clients = [usage(v.cli) for v in live if v.cli]
        harness = ui - baseline + sum(hosts) + sum(keepers)
        # A multiplexer keeps the session in its own server and attaches through its own client.
        # Count them too, or a backend without a keeper process appears to cost nothing.
        external = None if None in intermediates else sum(servers) + sum(intermediates) + sum(clients)
        emit(mode=mode, attached=attached, seconds=settle, sessions=len(sessions),
             warm_viewer=baseline, viewer=ui, relays=hosts, keepers=keepers,
             children=[usage(pid) for pid in children],
             external_servers=servers, external_intermediates=intermediates, external_clients=clients,
             mean_incremental_bytes=harness/len(sessions),
             mean_total_bytes=None if external is None else (harness+external)/len(sessions),
             load_start=load_start, load_end=os.getloadavg())
        for i, session in enumerate(sessions):
            if attached:
                viewer = live[i]
            else:
                viewer = Viewer(session)
                viewer.confirm_ready(session)
            viewer.key("Q")
    finally:
        for session in sessions:
            session.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("backend", choices=MODES)
    parser.add_argument("--keys", type=int, default=1000, choices=range(1, 1001), metavar="1..1000")
    parser.add_argument("--smoke", action="store_true", help="run the fixture and four echoes")
    parser.add_argument("--footprint", choices=["detached", "attached"])
    parser.add_argument("--history-footprint", action="store_true")
    parser.add_argument("--after-output", type=int, default=0, choices=range(0, 65), metavar="0..64",
                        help="print this many MiB of history text before the keys")
    args = parser.parse_args()
    if args.history_footprint:
        if args.backend not in ("zig", "zmx"):
            parser.error("history footprint supports zig and zmx")
        history_memory(args.backend)
    elif args.footprint:
        # Exercise the actual executable, relay and child before either long wait.
        subprocess.run([sys.executable, __file__, args.backend, "--smoke"],
                       stdout=sys.stderr, check=True)
        memory(args.backend, args.footprint == "attached")
    else:
        exercise(args.backend, 4 if args.smoke else args.keys, save_samples=not args.smoke,
                 after_output=args.after_output)
