"""TAM-77 fixture checks for one newly launched keeper. Seed 68, 120 x 40."""
import socket

from compare import Session, Viewer, emit, usage, wait_file


def connect(session):
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(30)
    sock.connect(str(session.path / "keeper.v1"))
    return sock


def check(mode):
    session = Session(mode)
    try:
        healthy = Viewer(session)
        healthy.confirm_ready(session)
        identity = session.identity()
        # Fixed chunks: BEGIN + incomplete CUP, then HJOIN + END68.
        resume = session.path / "resume-split"
        resume.touch()
        healthy.key("T")
        healthy.until(b"END68")
        reference = healthy.snapshot()
        assert b" JOIN" in reference[0].splitlines()[6]
        wait_file(session.path / "split-done")
        resume.unlink()
        for name in ("split", "split-done"):
            (session.path / name).unlink()
        healthy.key("T")
        healthy.until(b"BEGIN\x1b[7;2")
        wait_file(session.path / "split")
        healthy.close()
        resume.touch()
        wait_file(session.path / "split-done")
        healthy = Viewer(session)
        healthy.until(b"END68")
        assert healthy.snapshot() == reference

        with connect(session) as invalid:
            invalid.sendall(bytes((2, ord("A"), 120, 40)))
            assert invalid.recv(1) == b""
        healthy.command("G")
        healthy.command("R", 255, 255)
        healthy.resized()
        healthy.key("D")
        healthy.until(b" END")
        assert b"SIZE 40 120 END" in healthy.text()
        before = usage(session.proc.pid)
        healthy.command("R", 160, 64)
        healthy.resized()
        healthy.key("D")
        healthy.until(b" END")
        assert b"SIZE 64 160 END" in healthy.text()
        after_resize = usage(session.proc.pid)
        if mode == "zig":
            # P0-10: extended u16 wide resize ('Q') up to 500x200; verify 220x70 and reject 501x70.
            healthy.sock.sendall(bytes((1, ord("Q"), 0, 0, 0, 220, 0, 70)))
            healthy.resized()
            healthy.key("D")
            healthy.until(b" END")
            assert b"SIZE 70 220 END" in healthy.text()
            healthy.sock.sendall(bytes((1, ord("Q"), 0, 0, 1, 245, 0, 70)))  # 501x70 rejected
            healthy.resized()
            healthy.key("D")
            healthy.until(b" END")
            assert b"SIZE 70 220 END" in healthy.text()
        healthy.command("R", 120, 40)
        healthy.resized()
        with connect(session) as slow:
            slow.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
            slow.sendall(bytes((1, ord("A"), 80, 24)))
            # Read the first snapshot byte so saturation starts with two attached viewers.
            assert slow.recv(1)
            for _ in range(64):
                healthy.key("S")
                healthy.until(b"BURST-END")
            buffered = 1
            while True:
                chunk = slow.recv(8192)
                if not chunk:
                    break
                buffered += len(chunk)
                assert buffered < 64 * 8192
        recovered = Viewer(session)
        recovered.until(b"BURST-END")
        assert recovered.snapshot() == healthy.snapshot()
        after_reattach = usage(session.proc.pid)
        healthy.key("D")
        healthy.until(b" END")
        assert session.identity() == identity
        emit(mode=mode, seed=68, split_replay=True, malformed_major_isolated=True,
             oversize_refused=True, slow_disconnected=True, healthy_bursts=64,
             slow_bytes=buffered, footprint_bytes=[before, after_resize, after_reattach])
        healthy.key("Q")
    finally:
        session.close()


if __name__ == "__main__":
    for backend in ("swift", "zig"):
        check(backend)
