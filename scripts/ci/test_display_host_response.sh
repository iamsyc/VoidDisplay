#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/ui_test_session.sh
source "$TOOL_ROOT/scripts/lib/ui_test_session.sh"
mkdir -p "$AI_TMP_DIR"
fixture="$(mktemp -d "$AI_TMP_DIR/host-response.XXXXXX")"
trap 'ui_session_release; rm -rf "$fixture"' EXIT
export VOIDDISPLAY_UI_SESSION_FIXTURE_MODE=1 VOIDDISPLAY_UI_SESSION_FIXTURE_ROOT="$fixture"
ui_session_acquire 0
env -u PYTHONOPTIMIZE PYTHONPATH="$TOOL_ROOT/scripts/lib" python3 -B - <<'PY'
import json, os, subprocess, sys, time
from display_host_response import NativeProcessSession, initial_displays, line_with_timeout, reap

def exercise(readings):
    started = []
    def inspect():
        count, actual = next(readings)
        if count is None:
            raise subprocess.CalledProcessError(1, "tool")
        if count != actual or not count:
            raise subprocess.CalledProcessError(78, "topology")
        return [{"serial": 42}]
    try:
        baseline = initial_displays(inspect)
        started.append(True)
        assert inspect() == baseline
        return "passed", bool(started)
    except SystemExit as error:
        assert error.code == 78
        return "blocked", bool(started)
    except subprocess.CalledProcessError:
        return "failed", bool(started)

stable = (1, 1)
assert exercise(iter([(1, 2)])) == ("blocked", False)
assert exercise(iter([(0, 0)])) == ("blocked", False)
assert exercise(iter([stable, stable])) == ("passed", True)
assert exercise(iter([stable, (1, 2)])) == ("failed", True)
assert exercise(iter([(None, 0)])) == ("failed", False)

processes = NativeProcessSession()
assert not processes.owns(os.getpid()) and not processes.owns(os.getppid())
for snippet, error in [
    ("print('{}')", None),
    ("os.write(1,b'{');os.write(1,b'}\\n')", None),
    ("os.write(1,b'{');os.read(0,1)", TimeoutError),
    ("os.write(1,b'x\\n')", json.JSONDecodeError),
    ("os.write(1,b'{')", EOFError),
]:
    child = subprocess.Popen([sys.executable, "-c", "import os;"+snippet],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        start = time.monotonic()
        try:
            value = line_with_timeout(child, timeout=1)
        except (TimeoutError, EOFError, ValueError) as exc:
            assert type(exc) is error, exc
            if error is TimeoutError:
                assert str(exc) == "partial response" and time.monotonic() - start < 3
        else:
            assert error is None and value == {}
    finally:
        assert reap(child) is not None
processes.wait_empty()

# Simulate a host left alive after its intermediate parent has already exited.
# Use another process group, as a driver can, and require forced cleanup.
host = """import os, signal
os.setpgid(0, 0)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
signal.alarm(15)
print(os.getpid(), flush=True)
signal.pause()
"""
launcher = 'import subprocess,sys; subprocess.Popen([sys.executable,"-c",sys.argv[1]])'
parent = subprocess.Popen([sys.executable, "-c", launcher, host], stdout=subprocess.PIPE)
try:
    orphan = line_with_timeout(parent)
    assert parent.wait(timeout=5) == 0 and processes.owns(orphan)
    try:
        processes.wait_empty(timeout=0)
    except TimeoutError:
        pass
    else:
        raise AssertionError("An exited parent hid a surviving native host")
finally:
    reap(parent)
    processes.reap_remaining(timeout=1)
assert not processes.owns(orphan)
PY
ui_session_release
# shellcheck disable=SC2016
bash -eu -c '
	source "$1"
	ui_session_enter 0
	trap ui_session_release EXIT
	ui_session_run python3 -B - "$2"
' _ "$TOOL_ROOT/scripts/lib/ui_test_session.sh" "$fixture" <<'PY' &
import pathlib, signal, sys
folder = pathlib.Path(sys.argv[1])
def cancel(*args):
    (folder / 'cleanup').write_text('held' if (folder / 'ui-test.token').is_file() else 'released')
    sys.exit(143)
signal.signal(signal.SIGTERM, cancel)
(folder / 'entered').touch()
signal.pause()
PY
owner=$!
until [[ -f "$fixture/entered" ]]; do
	if ! kill -0 "$owner" 2>/dev/null || ((SECONDS > 15)); then
		kill -TERM "$owner" 2>/dev/null || :
		exit 1
	fi
	sleep 0.02
done
kill -TERM "$owner"
rc=0
wait "$owner" || rc=$?
[[ "$rc" == 143 && "$(<"$fixture/cleanup")" == held && ! -e "$fixture/ui-test.token" ]]
ui_session_acquire 0
echo "Host response, bounded exit and session handoff passed."
