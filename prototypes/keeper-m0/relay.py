"""One disposable host connection. Only the harness starts this program."""
import fcntl
import os
import pty
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import termios
import time

ZMX = os.path.abspath(os.environ.get(
    "M0_ZMX", "/Applications/supacode.app/Contents/Resources/zmx/zmx"))
FIXTURE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixture.sh")
SHELL = ["/bin/bash", "--noprofile", "--norc", FIXTURE]
SEARCH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"


ZMX_MODES = ("zmx", "zmx-1.0.2")


def zmx_binary(mode):
    if mode == "zmx":
        return ZMX
    path = os.environ.get("M0_ZMX_1", "")
    if mode != "zmx-1.0.2" or not os.path.isabs(path):
        raise ValueError("zmx-1.0.2 needs an absolute M0_ZMX_1 path")
    return path


def tool(name):
    """A multiplexer's executable: M0_<NAME> if set, else the first one on SEARCH."""
    found = os.environ.get("M0_" + name.upper()) or shutil.which(name, path=SEARCH)
    if not found:
        raise FileNotFoundError(name + " is not installed")
    return os.path.realpath(found)


def zellij(here=None):
    here = here or os.getcwd()
    return [tool("zellij"), "--config", os.path.join(here, "zellij.kdl")]


def prepare(mode, env):
    """Zellij ignores a layout's command under this headless client and opens its default shell
    instead. Before the first client, start the session in the background, run the fixture in a
    new pane and close every other pane, so the fixture is the only, focused pane."""
    if mode != "zellij" or os.path.exists("zellij.ready"):
        return

    def run(*args):
        return subprocess.run([*zellij(), *args], env=env, capture_output=True, text=True, timeout=60)

    if run("attach", "--create-background", "fixture").returncode:
        raise RuntimeError("zellij did not start the session")
    fixture = ""
    for _ in range(100):  # The session accepts commands a moment after it starts.
        if "fixture" in run("list-sessions", "--short", "--no-formatting").stdout.split():
            started = run("--session", "fixture", "run", "--cwd", os.getcwd(), "--close-on-exit", "--", *SHELL)
            fixture = started.stdout.strip() if started.returncode == 0 else ""
            if fixture:
                break
        time.sleep(.1)
    if not fixture:
        raise RuntimeError("zellij did not run the fixture")
    for line in run("--session", "fixture", "action", "list-panes").stdout.splitlines()[1:]:
        pane = line.split()[0] if line.split() else ""
        if pane and pane != fixture:
            run("--session", "fixture", "action", "close-pane", "--pane-id", pane)
    open("zellij.ready", "w").close()


def shpool(here=None):
    here = here or os.getcwd()
    return [tool("shpool"), "-s", os.path.join(here, "shpool.sock"), "-c", os.path.join(here, "shpool.toml")]


# Multiplexers attached through their own client in a PTY, as zmx is. Each creates the session
# "fixture" running the fixture on first attach and reattaches afterwards. Every socket, config
# and state path is inside the session's private directory, the current directory here.
CLIENTS = {
    **{mode: lambda mode=mode: [zmx_binary(mode), "attach", "fixture", *SHELL] for mode in ZMX_MODES},
    "tmux": lambda: [tool("tmux"), "-S", "tmux.sock", "-f", "/dev/null", "new-session", "-A",
                     "-s", "fixture", *SHELL],
    # -ln: no login(1) between screen and the fixture, so screen's own process is its parent.
    "screen": lambda: [tool("screen"), "-c", "/dev/null", "-ln", "-xRR", "-S", "fixture", *SHELL],
    "dtach": lambda: [tool("dtach"), "-A", "dtach.sock", "-r", "none", *SHELL],
    # A path instead of a name: abduco otherwise appends the user and host name to its socket
    # path, and a long runner host name can push it past the 104-byte limit.
    "abduco": lambda: [tool("abduco"), "-A", os.path.join(os.getcwd(), "abduco.sock"), *SHELL],
    # shpool starts the shell in the account's home directory unless told otherwise, and its
    # daemon leaves the current directory, so every path it gets is absolute.
    "shpool": lambda: [*shpool(), "attach", "--dir", os.getcwd(), "-c", " ".join(SHELL), "fixture"],
    "zellij": lambda: [*zellij(), "attach", "fixture"],
}
# Clients that ignore a terminated PTY or a signal are detached with their own command first.
DETACH = {
    "screen": lambda: [tool("screen"), "-S", "fixture", "-X", "detach"],
    "shpool": lambda: [*shpool(), "detach", "fixture"],
}


def environment(mode, here=None):
    here = here or os.getcwd()
    if mode in ZMX_MODES:
        return dict(PATH="/bin:/usr/bin", TERM="xterm-256color", SHELL="/bin/bash", HOME=here,
                    ZMX_DIR=here, ZMX_DIR_MODE="0700")
    for name in ("screen", "run", "config", "state", "cache", "data"):
        os.makedirs(os.path.join(here, name), mode=0o700, exist_ok=True)
    if not os.path.exists(os.path.join(here, "zellij.kdl")):
        with open(os.path.join(here, "zellij.kdl"), "w") as config:
            config.write("show_startup_tips false\nshow_release_notes false\n")
    if not os.path.exists(os.path.join(here, "shpool.toml")):
        with open(os.path.join(here, "shpool.toml"), "w") as config:
            config.write('norc = true\nprompt_prefix = ""\n')
    return dict(PATH="/bin:/usr/bin", TERM="xterm-256color", SHELL="/bin/bash", HOME=here,
                LANG="en_US.UTF-8", TMPDIR=here, TMUX_TMPDIR=here, SCREENDIR=os.path.join(here, "screen"),
                ABDUCO_SOCKET_DIR=here, XDG_RUNTIME_DIR=os.path.join(here, "run"),
                XDG_CONFIG_HOME=os.path.join(here, "config"), XDG_STATE_HOME=os.path.join(here, "state"),
                XDG_CACHE_HOME=os.path.join(here, "cache"), XDG_DATA_HOME=os.path.join(here, "data"),
                ZELLIJ_SOCKET_DIR=os.path.join(here, "run"))


def size(fd, cols, rows):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


def serve(mode, peer, cols, rows):
    if mode in CLIENTS:
        master, slave = pty.openpty()
        size(slave, cols, rows)
        # The CLI needs its own controlling terminal.
        def claim():
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

        env = environment(mode)
        prepare(mode, env)
        proc = subprocess.Popen(CLIENTS[mode](), stdin=slave, stdout=slave, stderr=slave,
                                preexec_fn=claim, env=env)
        os.close(slave)
        backend = master
    else:
        conn = socket.socket(socket.AF_UNIX)
        conn.connect("keeper.v1")
        conn.sendall(bytes([1, ord("A"), cols, rows]))
        backend = conn.fileno()
    peer.sendall(struct.pack("!I", proc.pid if mode in CLIENTS else 0))
    incoming = bytearray()
    try:
        while True:
            ready, _, _ = select.select([peer, backend], [], [])
            if peer in ready:
                data = peer.recv(1024)
                if not data:
                    break
                incoming.extend(data)
                while len(incoming) >= 4:
                    frame = incoming[:4]
                    del incoming[:4]
                    if mode not in CLIENTS:
                        conn.sendall(frame)
                    elif frame[1] == ord("K"):
                        os.write(master, frame[2:3])
                    elif frame[1] == ord("R"):
                        size(master, frame[2], frame[3])
                        proc.send_signal(signal.SIGWINCH)
            if backend in ready:
                data = os.read(backend, 8192)
                if not data:
                    break
                peer.sendall(data)
    finally:
        if mode in ZMX_MODES:
            os.close(master)
            if proc.poll() is None:
                proc.terminate()
            proc.wait(timeout=4)
        elif mode in CLIENTS:
            detach(mode, proc, master, env)
        else:
            conn.close()


def detach(mode, proc, master, env):
    """Leaves the session running: the client's own detach command if it has one, then the PTY."""
    if mode in DETACH and proc.poll() is None:
        subprocess.run(DETACH[mode](), env=env, timeout=10, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            pass
    os.close(master)
    for stop in (proc.terminate, proc.kill):
        if proc.poll() is not None:
            break
        stop()
        try:
            proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            pass


if __name__ == "__main__":
    try:
        serve(sys.argv[1], socket.socket(fileno=int(sys.argv[2])), *map(int, sys.argv[3:]))
    except (BrokenPipeError, ConnectionResetError):
        pass
    except OSError as e:
        if e.errno != 5:  # PTY EOF on child exit
            raise
