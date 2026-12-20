"""Give the Swift test a foreground process with a private PTY. The hook has no tty in common with it."""
import os
import pty
import select
import signal
import sys
import tty

signal.alarm(10)
control, done = os.pipe()
ready, started = os.pipe()
full = sys.argv[1] == "full"
pid, master = pty.fork()
if pid == 0:
    os.close(done)
    tty.setraw(0)
    os.close(ready)
    if full:
        os.set_blocking(1, False)
        try:
            while True:
                os.write(1, b"x" * 4096)
        except BlockingIOError:
            pass
    os.write(started, b"R")
    os.read(control, 1)
    os._exit(1 if select.select([0], [], [], 0)[0] else 0)

os.close(control)
os.close(started)
try:
    assert os.read(ready, 1) == b"R"
    print(pid, flush=True)
    assert sys.stdin.buffer.read(1) == b"!"
    output = os.read(master, 4096) if not full and select.select([master], [], [], 2)[0] else b""
    os.write(done, b"!")
    _, status = os.waitpid(pid, 0)
    sys.stdout.buffer.write(output)
    sys.exit(os.waitstatus_to_exitcode(status))
finally:
    os.close(ready)
    os.close(master)
    os.close(done)
