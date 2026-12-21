"""Run via build.sh managed-test. Every connection uses a fresh fixture directory."""
from contextlib import closing
import ctypes
import errno
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import tempfile
import time
import unittest

import shell_test as shell
from compare import lib

STAGE = Path(os.environ["KEEPER_TEST_STAGE"])
# Loading Security and checking one peer adds about 1.8 MiB to a process. A watch adds a few pages.
WATCH_GROWTH = 512 * 1024
NOTICE = shell.frame("U")


def read_exact(sock, count):
    data = bytearray()
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            raise EOFError("keeper closed inside a frame")
        data.extend(chunk)
    return bytes(data)


def read_frame(sock):
    """Return (header, None) for a notice and (header, VT) for a grid."""
    head = read_exact(sock, 4)
    if head == NOTICE:
        return head, None
    if head[:2] != b"\x01S":
        raise AssertionError(f"unexpected frame {head!r}")
    return head, read_exact(sock, int.from_bytes(read_exact(sock, 4), "big"))


def read_grid(sock):
    """Skip a notice queued before the request."""
    while True:
        head, vt = read_frame(sock)
        if vt is not None:
            return vt


def quiet(sock, seconds):
    return not select.select([sock], [], [], seconds)[0]


def snapshots_until(sock, marker, pause=0.0):
    """Answer each notice with one S. Return how many notices the marker took. Quote the marker
    in the typed command (FLOOD''ED) so its echo cannot match."""
    for count in range(1, 1000):
        if pause:
            assert select.select([sock], [], [], 8)[0]
            time.sleep(pause)
            # However much output arrived meanwhile, exactly one notice waits.
            assert sock.recv(4096, socket.MSG_DONTWAIT) == NOTICE
        else:
            assert read_exact(sock, 4) == NOTICE
        sock.sendall(shell.frame("S"))
        if marker in read_grid(sock):
            return count
    raise AssertionError("marker never reached the grid")


class NetcatPeer:
    def private_copy(self, binary):
        directory = tempfile.TemporaryDirectory(dir="/tmp", prefix="tm145-keeper-")
        self.addCleanup(directory.cleanup)
        return Path(shutil.copy2(binary, directory.name))

    def controller_connection(self, request):
        # nc opens the keeper connection itself. The socketpair only drives its stdio.
        client, relay = socket.socketpair()
        self.addCleanup(client.close)
        with relay:
            nc = subprocess.Popen(["/usr/bin/nc", "-U", self.endpoint], stdin=relay, stdout=relay)
        self.addCleanup(shell.stop_process, nc)
        self.relays = getattr(self, "relays", {})
        self.relays[client.fileno()] = nc
        client.settimeout(8)
        client.sendall(request)
        return client

    def hang_up(self, connection):
        # nc keeps its keeper connection open after its stdin closes, so end nc itself.
        nc = self.relays.pop(connection.fileno())
        connection.close()
        shell.stop_process(nc)


class ManagedShell(NetcatPeer, shell.Shell):
    # Repeat the complete shell lifecycle with two independent, verified peers.
    binary = STAGE / "fixture-keeper"
    mode = "--managed-shell"

    def test_one_shot_grant_discards_partial_input_and_honors_bracketed_paste(self):
        keeper = self.start()
        with closing(self.controller_connection(shell.frame("C", 0, 8))) as partial:
            self.assertEqual(shell.receive(partial, shell.frame("G")), shell.frame("G"))
            partial.sendall(b"broken")
            with closing(self.controller_connection(shell.frame("C", 0, 1))) as busy:
                self.assertEqual(shell.receive(busy), b"")
            partial.shutdown(socket.SHUT_WR)
            self.assertEqual(shell.receive(partial), b"")
        payload = b"one\ntwo"
        expected = b"\x1b[200~" + payload + b"\x1b[201~\r"
        with closing(self.controller_connection(shell.frame("A"))) as owner:
            shell.receive(owner, b"rosta$")
            owner.sendall(shell.frame("G"))
            shell.type_bytes(owner, b"stty raw -echo; printf '\\033[?2004hREADY'; "
                                    + f"dd bs=1 count={len(expected)} of=received 2>/dev/null; ".encode()
                                    + b"stty sane; exit 23\n")
            shell.receive(owner, b"\x1b[?2004hREADY")
            owner.shutdown(socket.SHUT_WR)
            shell.receive(owner)
        with closing(self.controller_connection(shell.frame("C", 0, len(payload)))) as control:
            self.assertEqual(shell.receive(control, shell.frame("G")), shell.frame("G"))
            control.sendall(payload)
            self.assertEqual(shell.receive(control), shell.frame("T"))
        self.assertEqual(keeper.wait(timeout=5), 23)
        self.assertEqual((self.path / "received").read_bytes(), expected)

    def test_keyboard_grant_discards_partial_turn_and_refuses_resize(self):
        keeper = self.start(size_control=True)
        with closing(self.controller_connection(shell.frame("J"))) as keys:
            self.assertEqual(shell.receive(keys, shell.frame("G")), shell.frame("G"))
            with closing(self.controller_connection(shell.frame("J"))) as busy:
                self.assertEqual(shell.receive(busy), shell.frame("B"))
            with closing(self.controller_connection(shell.frame("Z"))) as geometry:
                self.assertEqual(shell.receive(geometry, shell.frame("G")), shell.frame("G"))
            keys.sendall(shell.frame("I", 0, 10) + b"bad")
            keys.shutdown(socket.SHUT_WR)
            self.assertEqual(shell.receive(keys), b"")
        for invalid in (shell.frame("R", 60, 10), shell.frame("I"), shell.frame("I", 32, 1)):
            with closing(self.controller_connection(shell.frame("J"))) as keys:
                self.assertEqual(shell.receive(keys, shell.frame("G")), shell.frame("G"))
                keys.sendall(invalid)
                self.assertEqual(shell.receive(keys), b"")
        with closing(self.controller_connection(shell.frame("J"))) as keys:
            self.assertEqual(shell.receive(keys, shell.frame("G")), shell.frame("G"))
            command = b"stty size > size; exit 29\r"
            keys.sendall(shell.frame("I", 0, len(command)) + command)
            self.assertEqual(keeper.wait(timeout=5), 29)
        self.assertEqual((self.path / "size").read_text(), "40 120\n")

    def test_keyboard_notice_follows_output_once_per_snapshot(self):
        keeper = self.start()
        with closing(self.controller_connection(shell.frame("J", 0, 1))) as keys:
            self.assertEqual(read_exact(keys, 4), shell.frame("G"))
            keys.sendall(shell.frame("S"))
            while b"rosta$" not in read_grid(keys) or not quiet(keys, .3):
                keys.sendall(shell.frame("S"))
            command = b"stty -echo; for i in 1 2 3 4 5; do printf x; sleep .1; done; echo; echo PA''CED\r"
            keys.sendall(shell.frame("I", 0, len(command)) + command)
            self.assertEqual(read_exact(keys, 4), NOTICE)
            time.sleep(1)  # Five separate writes and the prompt, but no second notice without an S.
            self.assertTrue(quiet(keys, 0))
            keys.sendall(shell.frame("S"))
            self.assertIn(b"PACED", read_grid(keys))
            exit_command = b"exit 37\r"
            keys.sendall(shell.frame("I", 0, len(exit_command)) + exit_command)
            self.assertEqual(keeper.wait(timeout=5), 37)

    def test_change_watch_coalesces_a_flood_and_plain_grants_get_no_notice(self):
        keeper = self.start()
        with closing(self.attach(shell.frame("S", 0, 1))) as watch, \
                closing(self.controller_connection(shell.frame("J"))) as keys:
            read_grid(watch)
            self.assertEqual(read_exact(keys, 4), shell.frame("G"))
            command = b"stty -echo; head -c 1048576 /dev/zero | tr '\\0' x; echo; echo FLOOD''ED\r"
            keys.sendall(shell.frame("I", 0, len(command)) + command)
            # Hundreds of PTY reads, one notice per 50 ms snapshot.
            snapshots = snapshots_until(watch, b"FLOODED", pause=.05)
            self.assertLess(snapshots, 200)
            self.assertTrue(quiet(keys, .3))  # J 0 0 keeps the original protocol.
            with closing(self.attach(shell.frame("H") + bytes(8))) as history:
                page = shell.receive(history)
                self.assertEqual(page[:2], b"\x01H")
                self.assertGreater(int.from_bytes(page[4:12], "big"), 0)
                self.assertIn(b"FLOODED", page[16:])
            # A one-shot history read leaves the watch and the plain keyboard grant usable.
            command = b"echo STILL''WATCHING\r"
            keys.sendall(shell.frame("I", 0, len(command)) + command)
            snapshots_until(watch, b"STILLWATCHING")
            exit_command = b"exit 41\r"
            keys.sendall(shell.frame("I", 0, len(exit_command)) + exit_command)
            self.assertEqual(keeper.wait(timeout=5), 41)

    def test_slow_change_watch_holds_one_notice_and_never_blocks_the_shell(self):
        keeper = self.start()
        stalled = socket.socket(socket.AF_UNIX)
        self.addCleanup(stalled.close)
        with closing(self.controller_connection(shell.frame("J", 0, 1))) as keys:
            self.assertEqual(read_exact(keys, 4), shell.frame("G"))
            fill = b"stty -echo; head -c 9000 /dev/urandom | base64 -b 118; echo FILL''ED\r"
            keys.sendall(shell.frame("I", 0, len(fill)) + fill)
            snapshots_until(keys, b"FILLED")
            # Its first grid is a full screen, which the reader never takes.
            stalled.connect(str(self.endpoint))
            stalled.sendall(shell.frame("S", 0, 1))
            time.sleep(.3)
            flood = b"head -c 1048576 /dev/zero | tr '\\0' y; echo; exit 43\r"
            keys.sendall(shell.frame("I", 0, len(flood)) + flood)
            self.assertEqual(keeper.wait(timeout=10), 43)
        # The stalled reader holds its first grid and a single notice, however long the flood ran.
        stalled.settimeout(8)
        self.assertGreater(len(read_grid(stalled)), 3000)
        self.assertEqual(read_exact(stalled, 4), NOTICE)
        self.assertEqual(stalled.recv(4096), b"")

    def test_stalled_size_admission_serves_the_controller_and_refuses_the_late_peer(self):
        self.start(size_control=True)
        with closing(self.controller_connection(shell.frame("L", 83, 26))) as owner:
            self.assertEqual(read_exact(owner, 4), shell.frame("G"))
            gate = self.path / "hold-admission.fifo"
            os.mkfifo(gate, 0o600)
            # A verified fixture peer asks for a read. Hold its in-process check before it answers.
            with closing(self.controller_connection(shell.frame("S"))) as pending:
                until = time.monotonic() + 5
                while True:
                    try:
                        writer = os.open(gate, os.O_WRONLY | os.O_NONBLOCK)
                        break
                    except OSError as error:
                        if error.errno != errno.ENXIO or time.monotonic() >= until:
                            raise
                        time.sleep(.01)
                try:
                    shell.type_bytes(owner, b"echo still''running\r")
                    shell.receive(owner, b"stillrunning")
                    pending.settimeout(3)
                    self.assertEqual(pending.recv(4), b"")
                finally:
                    gate.unlink()
                    os.close(writer)
            # A late, valid answer belongs only to the expired peer. The next viewer verifies afresh.
            with closing(self.controller_connection(shell.frame("S"))) as fresh:
                self.assertIn(b"stillrunning", read_grid(fresh))

    def test_terminal_attach_and_separate_grants_exclude_each_other(self):
        self.start(size_control=True)
        attach = shell.frame("L", 83, 26)
        for claim in ("Z", "J"):
            with closing(self.controller_connection(shell.frame(claim))) as owner:
                self.assertEqual(read_exact(owner, 4), shell.frame("G"))
                with closing(self.controller_connection(attach)) as busy:
                    self.assertEqual(read_exact(busy, 4), shell.frame("B"))
                owner.shutdown(socket.SHUT_WR)
                shell.receive(owner)
        with closing(self.controller_connection(attach)) as owner:
            self.assertEqual(read_exact(owner, 4), shell.frame("G"))
            for claim in ("Z", "J"):
                with closing(self.controller_connection(shell.frame(claim))) as busy:
                    self.assertEqual(read_exact(busy, 4), shell.frame("B"))
            shell.type_bytes(owner, b"stty size; echo ok''42\r")
            shell.receive(owner, b"26 83\r\nok42")

    def test_notify_negotiation(self):
        self.start()
        with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"managed-keys-notify-v1\nnone\n")
        with closing(self.controller_connection(shell.frame("W", 1, 3))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"managed-keys-v1\nnone\n")
        for invalid in (shell.frame("J", 0, 2), shell.frame("J", 1, 1), shell.frame("S", 0, 2)):
            with closing(self.controller_connection(invalid)) as refused:
                self.assertEqual(shell.receive(refused), b"")

    def test_verified_watch_leaves_the_peer_check_out_of_the_keeper(self):
        keeper = self.start()
        before = lib.footprint(keeper.pid)
        for _ in range(3):
            with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
                self.assertEqual(shell.receive(watch, b"none\n"), b"managed-keys-notify-v1\nnone\n")
        self.assertGreater(before, 0)
        self.assertLess(lib.footprint(keeper.pid) - before, WATCH_GROWTH)
        # Grants verify in a short-lived forked copy of this in-memory keeper so CoreFoundation and
        # Security never stay mapped in the long-lived keeper either. Later watches still ask a copy.
        with closing(self.controller_connection(shell.frame("J"))) as keys:
            self.assertEqual(read_exact(keys, 4), shell.frame("G"))
        self.assertLess(lib.footprint(keeper.pid) - before, WATCH_GROWTH)
        with closing(self.controller_connection(shell.frame("W", 1, 3))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"managed-keys-v1\nnone\n")

    def test_watch_is_read_only_when_its_executable_is_gone(self):
        # No copy can start. The keeper does not run a watch's check itself.
        self.binary = self.private_copy(STAGE / "fixture-keeper")
        self.start()
        self.binary.unlink()
        with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-notify-v1\nnone\n")
        # A grant is still checked in the keeper.
        with closing(self.controller_connection(shell.frame("J"))) as keys:
            self.assertEqual(read_exact(keys, 4), shell.frame("G"))

    def replace_keeper(self, script):
        """Put a shell script at the running keeper's path, where the watch check starts its child."""
        replacement = self.binary.with_name("replacement")
        replacement.write_text("#!/bin/sh\n" + script)
        replacement.chmod(0o700)
        os.replace(replacement, self.binary)

    def test_watch_is_read_only_when_the_child_gives_no_answer(self):
        self.binary = self.private_copy(STAGE / "fixture-keeper")
        self.start()
        self.replace_keeper("exit 2\n")
        with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-notify-v1\nnone\n")
        self.replace_keeper("echo x\n")
        with closing(self.controller_connection(shell.frame("W", 1, 3))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-v1\nnone\n")

    def stalled_watch(self, granted_first):
        """The child that checks a watch never answers. The keeper keeps serving the PTY and its
        controller, ends the child at the deadline and offers that watcher a read-only session."""
        self.binary = self.private_copy(STAGE / "fixture-keeper")
        keeper = self.start()
        if granted_first:
            # The grant loads the check into the keeper. A later watch still asks a child.
            with closing(self.controller_connection(shell.frame("J"))) as keys:
                self.assertEqual(read_exact(keys, 4), shell.frame("G"))
        started = self.binary.with_name("started")
        self.replace_keeper(f"echo $$ > {started}\nexec /bin/sleep 60\n")
        with closing(self.controller_connection(shell.frame("A"))) as owner:
            shell.receive(owner, b"rosta$")
            asked = time.monotonic()
            with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
                while not (started.exists() and started.read_text().endswith("\n")):
                    self.assertLess(time.monotonic() - asked, 8)
                    time.sleep(.01)
                child = int(started.read_text())
                owner.sendall(shell.frame("G"))
                shell.type_bytes(owner, b"echo drained-$((6*7))\n")
                shell.receive(owner, b"drained-42")
                # The output arrived while the child was running and the watch had no answer.
                os.kill(child, 0)
                self.assertEqual(select.select([watch], [], [], 0)[0], [])
                self.assertEqual(shell.receive(watch, b"none\n"), b"screen-notify-v1\nnone\n")
                self.assertGreater(time.monotonic() - asked, 1.4)
            # The keeper signalled the child without waiting for it, and removes its process
            # entry on a later turn of the event loop.
            deadline = time.monotonic() + 8
            while True:
                try:
                    os.kill(child, 0)
                except ProcessLookupError:
                    break
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.01)
        self.assertIsNone(keeper.poll())

    def test_stalled_watch_check_does_not_hold_the_shell(self):
        self.stalled_watch(granted_first=False)

    def test_stalled_watch_check_after_a_grant_does_not_hold_the_shell(self):
        self.stalled_watch(granted_first=True)

    def test_refused_free_grant_between_verified_controllers(self):
        keeper = self.start()
        with closing(self.controller_connection(shell.frame("A"))) as owner:
            shell.receive(owner, b"rosta$")
            owner.sendall(shell.frame("G") + shell.frame("R", 83, 26))
            shell.type_bytes(owner, b"stty -echo; echo $$ > before; echo READY; read -r line; "
                                    b"echo \"$line\" > input; echo $$ > after; stty size > size\n")
            shell.receive(owner, b"READY\r\n")
            owner.shutdown(socket.SHUT_WR)
            shell.receive(owner)
        with closing(self.attach(shell.frame("A", 19, 7))) as observer:
            observer.sendall(shell.frame("R", 19, 7) + shell.frame("G"))
            shell.receive(observer)  # The peer failed verification with control free.
        with closing(self.attach(shell.frame("A"))) as observer:
            observer.sendall(shell.frame("I", ord("x")))
            shell.receive(observer)
        with closing(self.controller_connection(shell.frame("A"))) as next_owner:
            next_owner.sendall(shell.frame("G"))
            shell.type_bytes(next_owner, b"authorized\nexit 19\n")
            shell.receive(next_owner)
        self.assertEqual(keeper.wait(timeout=5), 19)
        self.assertEqual((self.path / "input").read_bytes(), b"authorized\n")
        self.assertEqual((self.path / "size").read_bytes(), b"26 83\n")
        self.assertEqual((self.path / "before").read_bytes(), (self.path / "after").read_bytes())


class Production(NetcatPeer, shell.ShellFixture):
    mode = "--managed-shell"

    def test_fixture_identity_cannot_claim_control(self):
        keeper = self.start()
        with closing(self.attach(shell.frame("A"))) as screen:
            shell.receive(screen, b"rosta$")
            with closing(self.controller_connection(shell.frame("A"))) as nc:
                shell.receive(nc, b"rosta$")
                nc.sendall(shell.frame("G"))
                shell.receive(nc)  # EOF while nc's stdin is still open.
            for command in (shell.frame("G"), shell.frame("K", ord("a")), shell.frame("I", ord("b"))):
                with closing(self.attach(shell.frame("A", 10, 3))) as ordinary:
                    ordinary.sendall(shell.frame("R", 10, 3) + command)
                    shell.receive(ordinary)
            with closing(self.attach(shell.frame("W"))) as watch:
                self.assertEqual(shell.receive(watch, b"\n"), b"none\n")
            with closing(self.attach(shell.frame("S"))) as preview:
                snapshot = shell.receive(preview)
                self.assertEqual(snapshot[:4], shell.frame("S", 120, 40))
                self.assertIn(b"rosta$", snapshot[8:])
            self.assertIsNone(keeper.poll())

    def test_replaced_executable_changes_the_advertisement_but_never_a_grant(self):
        # The watch check runs a copy of the keeper's executable. Put a keeper that accepts nc at
        # that path: nc is then offered the keyboard, and the running keeper still refuses it.
        self.binary = self.private_copy(shell.KEEPER)
        keeper = self.start()
        os.replace(self.private_copy(STAGE / "fixture-keeper"), self.binary)
        with closing(self.controller_connection(shell.frame("W", 1, 4))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"managed-keys-notify-v1\nnone\n")
        for claim in (shell.frame("J"), shell.frame("C", 0, 7), shell.frame("L", 80, 24)):
            with closing(self.controller_connection(claim)) as claimant:
                self.assertEqual(shell.receive(claimant), b"")
        with closing(self.controller_connection(shell.frame("A"))) as screen:
            shell.receive(screen, b"rosta$")
            screen.sendall(shell.frame("G") + shell.frame("I", ord("x")))
            self.assertNotIn(b"x", shell.receive(screen))
        self.assertIsNone(keeper.poll())

    def test_size_opt_in_requires_verified_host_even_for_preview(self):
        self.start(size_control=True)
        for request in (shell.frame("S"), shell.frame("W", 1, 2), shell.frame("Z")):
            try:
                with closing(self.attach(request)) as peer:
                    self.assertEqual(shell.receive(peer), b"")
            except (BrokenPipeError, ConnectionResetError):
                pass  # Rejected at accept, before request dispatch.

    def test_unsigned_peer_cannot_negotiate_or_submit(self):
        self.start()
        with closing(self.attach(shell.frame("W", 1, 1))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-v1\nnone\n")
        with closing(self.attach(shell.frame("W", 1, 3))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-v1\nnone\n")
        with closing(self.attach(shell.frame("W", 1, 4))) as watch:
            self.assertEqual(shell.receive(watch, b"none\n"), b"screen-notify-v1\nnone\n")
        for claim in (shell.frame("J"), shell.frame("J", 0, 1)):
            with closing(self.attach(claim)) as claimant:
                self.assertEqual(shell.receive(claimant), b"")
        with closing(self.attach(shell.frame("J"))) as claimant:
            self.assertEqual(shell.receive(claimant), b"")
        with closing(self.attach(shell.frame("C", 0, 7))) as claimant:
            self.assertEqual(shell.receive(claimant), b"")
        for blocked in (shell.frame("R", 0, 4), shell.frame("M", 0, 4), shell.frame("X")):
            with closing(self.attach(blocked)) as claimant:
                self.assertEqual(shell.receive(claimant), b"")

    def test_production_verifier_error(self):
        verify = ctypes.CDLL(str(STAGE / "peer.dylib")).verified_host
        self.assertEqual(verify(-1), 0)
        with socket.socket(socket.AF_UNIX) as unconnected:
            self.assertEqual(verify(unconnected.fileno()), 0)

    def test_production_verifier_requires_the_hardened_runtime(self):
        """TAM-200: ad-hoc copies of sleep, signed with and without the runtime and its opt-outs."""
        hardened = ctypes.CDLL(str(STAGE / "peer.dylib")).hardened_pid
        cases = {"plain": ([], None, 0), "runtime": (["--options", "runtime"], None, 1),
                 "debuggable": (["--options", "runtime"], "com.apple.security.get-task-allow", 0),
                 "no-library-validation": (["--options", "runtime"],
                                           "com.apple.security.cs.disable-library-validation", 0)}
        for name, (options, entitlement, expected) in cases.items():
            binary = self.path / ("sleep-" + name)
            binary.write_bytes(Path("/bin/sleep").read_bytes())
            binary.chmod(0o700)
            command = ["/usr/bin/codesign", "--force", "--sign", "-", *options]
            if entitlement:
                plist = self.path / (name + ".plist")
                plist.write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
                                 f"<key>{entitlement}</key><true/></dict></plist>")
                command += ["--entitlements", str(plist)]
            subprocess.run([*command, str(binary)], check=True, capture_output=True)
            process = subprocess.Popen([str(binary), "30"])
            self.addCleanup(shell.stop_process, process)
            time.sleep(0.3)
            with self.subTest(name):
                self.assertEqual(hardened(process.pid), expected)

    def signed_host_verdict(self, host):
        root = self.path.resolve() / Path(host).name
        root.mkdir(mode=0o700)
        keepers = root / "keepers"
        session = keepers / "demo"
        data = root / "data"
        for directory in (keepers, session, data):
            directory.mkdir(mode=0o700)
        address = session / "keeper.v1"
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(str(address))
            address.chmod(0o600)
            listener.listen(1)
            # A host run from its app bundle can wait about 35 s in HostConfig.defaultHostName (ProcessInfo.hostName,
            # a reverse DNS lookup) before it connects; a bare executable connects at once (TAM-206).
            listener.settimeout(60)
            process = subprocess.Popen([host, "serve", "--port", "0"],
                                       env={"TAMOK_KEEPER_ONLY_DIRECTORY": str(keepers), "TAMOK_DATA_DIR": str(data),
                                            "PATH": "/usr/bin:/bin", "LOG_LEVEL": "critical"},
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.addCleanup(shell.stop_process, process)
            peer, _ = listener.accept()
            with peer:
                peer.settimeout(5)
                self.assertEqual(peer.recv(4, socket.MSG_WAITALL), shell.frame("W", 1))
                return ctypes.CDLL(str(STAGE / "peer.dylib")).verified_host(peer.fileno())

    @unittest.skipUnless(os.environ.get("TAMOK_TEST_SIGNED_HOST"), "requires a signed keeper-only host")
    def test_signed_host_watch_peer(self):
        self.assertEqual(self.signed_host_verdict(os.environ["TAMOK_TEST_SIGNED_HOST"]), 1)

    @unittest.skipUnless(os.environ.get("TAMOK_TEST_UNHARDENED_HOST"), "requires a project-signed host without runtime")
    def test_signed_host_without_the_runtime_is_refused(self):
        self.assertEqual(self.signed_host_verdict(os.environ["TAMOK_TEST_UNHARDENED_HOST"]), 0)

    @unittest.skipUnless(os.environ.get("TAMOK_TEST_DEVELOPER_ID_HOST"), "requires the bundled host of a release build")
    def test_developer_id_host_watch_peer(self):
        """TAM-206: build-dmg --release signs the bundled host with Developer ID Application."""
        self.assertEqual(self.signed_host_verdict(os.environ["TAMOK_TEST_DEVELOPER_ID_HOST"]), 1)

    @unittest.skipUnless(os.environ.get("TAMOK_TEST_DEVELOPER_ID_UNHARDENED_HOST"),
                         "requires a Developer ID host signed without runtime")
    def test_developer_id_host_without_the_runtime_is_refused(self):
        self.assertEqual(self.signed_host_verdict(os.environ["TAMOK_TEST_DEVELOPER_ID_UNHARDENED_HOST"]), 0)

    @unittest.skipUnless(os.environ.get("TAMOK_TEST_WRONG_IDENTIFIER_HOST"),
                         "requires a project-signed host with another identifier")
    def test_host_with_another_identifier_is_refused(self):
        self.assertEqual(self.signed_host_verdict(os.environ["TAMOK_TEST_WRONG_IDENTIFIER_HOST"]), 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
