"""Run a Shipwright owner command on a disposable controlling terminal."""

import errno
import os
import pty
import select
import signal
import sys
import time


def main():
    answer, *command = sys.argv[1:]
    child, terminal = pty.fork()
    if child == 0:
        os.execvp(command[0], command)

    deadline = time.monotonic() + 10
    output = b""
    try:
        while time.monotonic() < deadline:
            ready, _, _ = select.select([terminal], [], [], 0.2)
            if not ready:
                continue
            try:
                chunk = os.read(terminal, 4096)
            except OSError as error:
                if error.errno != errno.EIO:
                    raise
                break
            if not chunk:
                break
            output += chunk
            if answer and b" [y/N] " in output:
                os.write(terminal, answer.encode() + b"\n")
                answer = ""
        else:
            os.kill(child, signal.SIGKILL)
            raise RuntimeError("owner command timed out")
    finally:
        os.close(terminal)
        _, status = os.waitpid(child, 0)
        sys.stdout.buffer.write(output)
    return os.waitstatus_to_exitcode(status)


if __name__ == "__main__":
    raise SystemExit(main())
