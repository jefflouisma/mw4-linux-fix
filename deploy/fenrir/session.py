#!/usr/bin/env python3
"""Serialize use of the persistent MW4 prefix and supervise one Fenrir launch."""

import errno
import fcntl
import os
import signal
import stat
import subprocess
import sys
import time

HOME = "/home/mw4"
ENTRYPOINT = "/usr/local/bin/mw4-entrypoint"
LOCK = ".session-lock"
CONTENDED = 75


def session_lock():
    directory = os.open(HOME, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    fd = None
    try:
        fd = os.open(LOCK, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=directory)
        held = os.fstat(fd)
        if not stat.S_ISREG(held.st_mode) or held.st_nlink != 1:
            raise OSError(errno.EINVAL, "session lock must be a regular file with one link")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        named = os.stat(LOCK, dir_fd=directory, follow_symlinks=False)
        if (named.st_dev, named.st_ino) != (held.st_dev, held.st_ino):
            raise OSError(errno.EAGAIN, "session lock was replaced while opening")
        return fd
    except BaseException:
        if fd is not None:
            os.close(fd)
        raise
    finally:
        os.close(directory)


def send(group, sig):
    try:
        os.killpg(group, sig)
        return True
    except ProcessLookupError:
        return False


def launch(lock, stop):
    child = subprocess.Popen([ENTRYPOINT], start_new_session=True, pass_fds=(lock,))
    deadline = None
    while child.poll() is None:
        if stop and deadline is None:
            send(child.pid, stop[0])
            deadline = time.monotonic() + 10
        if deadline is not None and time.monotonic() >= deadline:
            send(child.pid, signal.SIGKILL)
        try:
            child.wait(timeout=0.2)
        except subprocess.TimeoutExpired:
            continue
    if send(child.pid, signal.SIGTERM):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and send(child.pid, 0):
            time.sleep(0.1)
        send(child.pid, signal.SIGKILL)
    return child.returncode if child.returncode >= 0 else 128 - child.returncode


def main(hold):
    stop = []
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda received, _: stop.append(received))
    try:
        fd = session_lock()
    except BlockingIOError:
        print("MW4: another session is using the shared home.", file=sys.stderr)
        status = CONTENDED
    except OSError as error:
        print(f"MW4: could not open the session lock ({error}).", file=sys.stderr)
        status = 73
    else:
        try:
            status = launch(fd, stop)
        finally:
            os.close(fd)
    if hold and not stop:
        message = f"MW4 session failed (exit code {status})." if status else "MW4 process ended."
        print(message + " End the Moonlight session to retry.", file=sys.stderr, flush=True)
        while not stop:
            time.sleep(0.2)
    return 128 + stop[0] if stop else status


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:] == ["--hold"]))
