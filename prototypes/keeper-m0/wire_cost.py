"""Measure W, S and H over a local keeper socket with a disposable shell and synthetic rows."""
from contextlib import closing
from pathlib import Path
import argparse
import statistics
import tempfile
import time
import unittest

from history_test import Session
from shell_test import frame, receive
from status_test import BLOCKED, ROW


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('screen_packet', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir='/private/tmp') as tmp:
        cleanup = unittest.TestCase()
        try:
            session = Session(cleanup, Path(tmp) / 'shell')
            line = b'\x1b[36mfixture build log\x1b[0m ' + b'x' * 48
            session.feed(b'\n'.join([line] * 900) + b'\n' + BLOCKED)
            for op in ['W', 'S', 'H']:
                requests = len(frame(op)) + (8 if op == 'H' else 0)
                samples = []
                for run in range(46):
                    start = time.monotonic_ns()
                    with closing(session.connect(op)) as sock:
                        if op == 'H':
                            sock.sendall(bytes(8))
                        reply = receive(sock, b'\n') if op == 'W' else receive(sock)
                    elapsed = (time.monotonic_ns() - start) / 1e6
                    if run >= 5:
                        samples.append(elapsed)
                    if op == 'S':
                        assert reply[:2] == b'\x01S' and len(reply) > 8
                        if run == 0:
                            args.screen_packet.write_bytes(reply)
                    elif op == 'W':
                        assert reply == ROW
                    else:
                        assert reply[:2] == b'\x01H' and len(reply) > 16
                print(f'WIRE_ROSTA {op} request={requests} reply={len(reply)} n={len(samples)} '
                      f'median_ms={statistics.median(samples):.6f} p95_ms={sorted(samples)[38]:.6f}')
            session.exit()
        finally:
            cleanup.doCleanups()


if __name__ == '__main__':
    main()
