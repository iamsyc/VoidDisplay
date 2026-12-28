"""Run SwiftPM with independent build and test limits, including its children."""
import os
import selectors
import signal
import subprocess
import sys
import time


def run(command, build_limit=1200, test_limit=300):
    phase = "build"
    deadline = time.monotonic() + build_limit
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=None if command[1:3] == ["test", "list"] else subprocess.STDOUT,
                               start_new_session=True)
    with selectors.DefaultSelector() as events, process.stdout as stream:
        events.register(stream, selectors.EVENT_READ)
        tail = b""
        try:
            while events.select(max(0, deadline - time.monotonic())):
                chunk = os.read(stream.fileno(), 65536)
                if not chunk:
                    return process.wait(timeout=max(0, deadline - time.monotonic()))
                os.write(1, chunk)
                tail += chunk
                if phase == "build" and (b"Build complete!" in tail or b"Test run started" in tail):
                    phase = "test"
                    deadline = time.monotonic() + test_limit
                tail = tail[-128:]
                if time.monotonic() >= deadline:
                    break
        except subprocess.TimeoutExpired:
            pass
        finally:
            # A deadlocked test can outlive its SwiftPM parent.
            if process.returncode is None:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                    # Reap a runner that exited on TERM before signalling the group
                    # again. macOS can return EPERM for a zombie-only group.
                    try:
                        process.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        pass
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
    print(f"SwiftPM {phase} deadline exceeded", file=sys.stderr)
    return 124


def cancel(signum, _frame):
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, cancel)
    sys.exit(run(sys.argv[1:]))
