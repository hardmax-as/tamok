"""Give the Swift test a foreground process on a private PTY, in raw mode like Kimi's TUI or in line mode."""
import os
import pty
import signal
import sys
import termios
import tty

signal.alarm(10)
ready, started = os.pipe()
pid, master = pty.fork()
if pid == 0:
    signal.alarm(10)
    if sys.argv[1] == "raw":
        tty.setraw(0)
    os.write(started, b"R")
    signal.pause()
    os._exit(0)
os.close(started)
assert os.read(ready, 1) == b"R"
print(pid, flush=True)
if sys.stdin.buffer.read(1) == b"l":
    # Kimi restores line mode while the user writes in an external editor.
    mode = termios.tcgetattr(master)
    mode[3] |= termios.ICANON
    termios.tcsetattr(master, termios.TCSANOW, mode)
    print("line", flush=True)
    sys.stdin.buffer.read(1)
os.kill(pid, signal.SIGKILL)
os.waitpid(pid, 0)
