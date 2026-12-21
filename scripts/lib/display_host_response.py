"""Bound native responses and supervise only this run's processes."""
import json
import os
import selectors
import signal
import subprocess
import time


def initial_displays(inspect):
    """Only the first read, before host creation, may block without a failure."""
    try:
        displays = inspect()
    except subprocess.CalledProcessError as error:
        if error.returncode == 78:
            raise SystemExit(78) from error
        raise
    if any(d["serial"] in (4000932, 4000933) for d in displays):
        raise SystemExit(78)
    return displays


def line_with_timeout(process, timeout=5):
    deadline = time.monotonic() + timeout
    line = bytearray()
    with selectors.DefaultSelector() as poller:
        poller.register(process.stdout, selectors.EVENT_READ)
        while len(line) < 65536:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not poller.select(remaining):
                raise TimeoutError("partial response" if line else "host readiness")
            part = os.read(process.stdout.fileno(), 4096)
            if not part:
                raise EOFError("host exited before completing response")
            line.extend(part)
            if b"\n" in part:
                return json.loads(line)
    raise ValueError("oversized response")


def reap(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait(timeout=5)
    return child.returncode


class NativeProcessSession:
    """Keep the session leader alive across parent exit, driver timeouts and cleanup."""

    def __init__(self):
        os.setsid()
        self.leader = os.getpid()

    def owns(self, pid):
        if pid <= 1 or pid == self.leader:
            return False
        try:
            return os.getsid(pid) == self.leader
        except ProcessLookupError:
            return False

    def _members(self):
        # A host may be reparented or run in a separate process group. The private
        # session survives both changes. Read PIDs only, never command lines.
        listing = subprocess.check_output(["/bin/ps", "-x", "-o", "pid="], timeout=2)
        pids = [int(pid) for pid in listing.split()]
        if self.leader not in pids:
            raise RuntimeError("Incomplete native process listing")
        return [pid for pid in pids if self.owns(pid)]

    def wait_empty(self, timeout=5):
        deadline = time.monotonic() + timeout
        while self._members():
            if time.monotonic() >= deadline:
                raise TimeoutError("Native descendant did not exit")
            time.sleep(.05)

    def reap_remaining(self, timeout=3):
        for sig in (signal.SIGTERM, signal.SIGKILL):
            members = self._members()
            if not members:
                return
            for pid in members:
                if self.owns(pid):
                    try:
                        os.kill(pid, sig)
                    except ProcessLookupError:
                        pass
            try:
                self.wait_empty(timeout)
                return
            except TimeoutError:
                if sig == signal.SIGKILL:
                    raise
