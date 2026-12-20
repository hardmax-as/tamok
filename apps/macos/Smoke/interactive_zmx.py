"""Private Bash and full-screen byte witnesses for NativeInteractiveTests."""
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time
import tty

ZMX = "/Applications/supacode.app/Contents/Resources/zmx/zmx"


def witness():
    tty.setraw(0)
    expected = "ø".encode() + b"\x1bOA\x03\x1b[200~" + "雪\nabc".encode() + b"\x1b[201~"
    application_bytes = len(expected)
    expected += b"\x1b[A" + "布".encode()
    prefix = bytearray()
    total = 0
    # Produce a burst before painting the final alternate-screen checkpoint.
    os.write(1, b"row\r\n" * 6000 + b"\x1b[?1049h\x1b[?1h\x1b[?2004h\x1b[2J\x1b[2;4HREADY")
    while not Path("../finish").exists():
        rows, cols = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8)))[:2]
        if select.select([0], [], [], .02)[0]:
            data = os.read(0, 8192)
            if not data:
                break
            for byte in data:
                if total < len(expected):
                    prefix.append(byte)
                    if len(prefix) == application_bytes:
                        os.write(1, b"\x1b[?1l\x1b[?2004l")
                elif byte in (97, 98):
                    color = b"255;0;0" if byte == 97 else b"0;255;0"
                    paint = b"\x1b[48;2;" + color + b"m"
                    for row in range(2, 7):
                        paint += f"\x1b[{row};4H".encode() + bytes([byte]) * 24
                    os.write(1, paint + b"\x1b[0m\x1b[2;16H")
                total += 1
        Path("next").write_text(f"{os.getpid()} {os.tcgetpgrp(0)} {rows} {cols} {total} {int(expected.startswith(prefix))}")
        os.replace("next", "sample")


def output_load():
    deadline = time.monotonic()
    while not Path("../finish").exists():
        os.write(1, b"fixture output row\r\n" * 10)
        deadline += .1
        time.sleep(max(0, deadline - time.monotonic()))


def fixtures(root, load=False, sibling_witness=False):
    assert root.is_absolute() and root.stat().st_mode & 0o777 == 0o700
    children = []
    stopped = False

    def stop(*_):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGTERM, stop)
    try:
        names = [f"load-{i:02d}" for i in range(38)] if load else ["north", "south"]
        for index, name in enumerate(names):
            cwd = root / name
            cwd.mkdir(mode=0o700)
            os.symlink(os.path.abspath(__file__), cwd / "fixture.py")
            rc = "echo $$ $PPID > identities; unset HISTFILE; PS1='READY> '; go() { /usr/bin/python3 fixture.py witness; };\n"
            if load and index < 4:
                rc += "/usr/bin/python3 fixture.py output; exit\n"
            elif name == "south" or sibling_witness:
                rc += "go; exit\n"
            (cwd / "rc").write_text(rc)
            master, slave = pty.openpty()
            rows, cols = (40, 120) if os.getenv("TAMOK_MATCHED_KEYBOARD") == "1" else (12, 40)
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

            def claim():
                os.setsid()
                fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

            env = dict(ZMX_DIR=str(root / "sockets"), HOME=str(cwd), PATH="/usr/bin:/bin",
                       TERM="xterm-256color", SHELL="/bin/bash", ZMX_DIR_MODE="0700")
            child = subprocess.Popen([ZMX, "attach", "--labels", "title=" + name, name, "/bin/bash", "--noprofile",
                                      "--rcfile", "rc", "-i"], stdin=slave, stdout=slave, stderr=slave, cwd=cwd,
                                     preexec_fn=claim, env=env)
            os.close(slave)
            children.append((child, master, env, name))
            (cwd / "attach-pid").write_text(str(child.pid))
        while not stopped and not (root / "finish").exists() and os.getppid() != 1:
            for fd in select.select([c[1] for c in children], [], [], .05)[0]:
                os.read(fd, 65536)
    finally:
        (root / "finish").touch()
        for child, master, env, name in children:
            subprocess.run([ZMX, "kill", "--force", name], env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
            os.close(master)
            if child.poll() is None:
                child.terminate()
            child.wait(timeout=3)


if __name__ == "__main__":
    if sys.argv[1] == "witness":
        witness()
    elif sys.argv[1] == "output":
        output_load()
    else:
        fixtures(Path(sys.argv[1]), load=sys.argv[2:] == ["load"], sibling_witness=sys.argv[2:] == ["two-witnesses"])
