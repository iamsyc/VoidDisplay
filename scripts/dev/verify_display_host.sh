#!/usr/bin/env bash
set -euo pipefail

# Real native acceptance, intentionally separate from automated unit/UI tests.
# Creates temporary displays without changing saved app configuration.
# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"

cd "$ROOT_DIR"
require_xcode_build_environment

# shellcheck source=scripts/lib/ui_test_session.sh
source "$TOOL_ROOT/scripts/lib/ui_test_session.sh"
# shellcheck source=scripts/lib/signed_runtime.sh
source "$TOOL_ROOT/scripts/lib/signed_runtime.sh"
# shellcheck source=scripts/lib/checkpoint.sh
source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
require_repository_tool_root "Native acceptance"
[[ "${GITHUB_ACTIONS:-false}" != true && -z "${VOIDDISPLAY_UI_SESSION_FIXTURE_MODE:-}" ]] || die "Local desktop only."
if [[ "${1:-}" == --validate-host ]]; then
	root="${VOIDDISPLAY_SIGNED_ROOT:?Missing output owner}"
	ui_session_validate_wrapper
	[[ "$2" == "$root/xcode-build/DerivedData/Build/Products/Debug/VoidDisplay.app/Contents/MacOS/VoidDisplayHost" ]] || die "Host path mismatch."
	verify_signed_runtime "$root" "$VOIDDISPLAY_NATIVE_SOURCE" "$VOIDDISPLAY_NATIVE_SUMMARY"
	exit 0
fi
SUMMARY="$(normalize_path "${1:?Usage: verify_display_host.sh signed-runtime-summary.json [output-directory]}")"
OUT_DIR="$(normalize_path "${2:-$(make_artifact_dir display-host-acceptance)}")"
mkdir -p "$OUT_DIR"
require_command jq xcrun codesign swift rg
select_required_xcode
root="$(cd "$(dirname "$SUMMARY")" && pwd -P)"
[[ "$SUMMARY" == "$root/signed-runtime-summary.json" ]] || die "Unexpected summary path."
signed_output_enter "$root"
VOIDDISPLAY_NATIVE_SUMMARY="$(shasum -a 256 <"$SUMMARY" | awk '{print $1}')"
VOIDDISPLAY_NATIVE_SOURCE="$(source_tree_fingerprint)"
export VOIDDISPLAY_NATIVE_SUMMARY VOIDDISPLAY_NATIVE_SOURCE
verify_signed_runtime "$root" "$VOIDDISPLAY_NATIVE_SOURCE" "$VOIDDISPLAY_NATIVE_SUMMARY"
HOST_PATH="$(jq -er .display_host_path "$SUMMARY")"
swift build --product DisplayHostAcceptance >"$OUT_DIR/driver-build.log" 2>&1
scan_build_log_for_diagnostics "Native acceptance" "$OUT_DIR/driver-build.log"
bin_dir="$(swift build --show-bin-path)"
cat >"$OUT_DIR/InspectDisplays.swift" <<'SWIFT'
import CoreGraphics
import Foundation
func unavailable(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(78)
}
var count: UInt32 = 0
guard CGGetOnlineDisplayList(0, nil, &count) == .success else { unavailable("display_enumeration_failed") }
guard count > 0 else { unavailable("no_online_displays") }
var ids = [CGDirectDisplayID](repeating: 0, count: Int(count)+1)
var actual: UInt32 = 0
guard CGGetOnlineDisplayList(count+1, &ids, &actual) == .success else { unavailable("display_read_failed") }
guard count == actual else { unavailable("display_count_changed") }
ids.removeLast()
let main = CGMainDisplayID()
let serial = CGDisplaySerialNumber(main)
guard Set(ids).count == ids.count, ids.filter({ CGDisplayIsMain($0) != 0 }) == [main],
      serial != 0, ids.filter({ CGDisplaySerialNumber($0) == serial }).count == 1 else { unavailable("ambiguous_primary_display") }
let result = ids.prefix(Int(count)).map { id -> [String: Any] in
    var data: [String: Any] = ["displayID": id, "vendor": CGDisplayVendorNumber(id), "product": CGDisplayModelNumber(id), "serial": CGDisplaySerialNumber(id), "isMain": CGDisplayIsMain(id) != 0]
    if let mode = CGDisplayCopyDisplayMode(id) {
        data.merge(["modeID": mode.ioDisplayModeID, "width": mode.width, "height": mode.height, "pixelWidth": mode.pixelWidth,
                    "pixelHeight": mode.pixelHeight, "refreshRate": mode.refreshRate]) { _, value in value }
    }
    return data
}
print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
SWIFT
xcrun swiftc -swift-version 6 "$OUT_DIR/InspectDisplays.swift" -o "$OUT_DIR/inspect-displays"
ui_session_enter 0
trap ui_session_release EXIT
require_source_tree_unchanged "$VOIDDISPLAY_NATIVE_SOURCE" "native preparation"
ui_session_run env -u PYTHONOPTIMIZE PYTHONPATH="$TOOL_ROOT/scripts/lib" python3 -B - "$HOST_PATH" "$OUT_DIR" "$bin_dir/DisplayHostAcceptance" <<'PY'
import hashlib, json, pathlib, signal, subprocess, sys, time
if not __debug__: raise RuntimeError("Native assertions are disabled")
from display_host_response import NativeProcessSession, initial_displays, line_with_timeout, reap
host, out, driver = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
processes = NativeProcessSession()
def interrupted(number, frame):
    raise InterruptedError("cancelled")
signal.signal(signal.SIGTERM, interrupted)
def inspect():
    return sorted(json.loads(subprocess.check_output([str(out / 'inspect-displays')], text=True, timeout=5)), key=lambda d: d['displayID'])
def protected():
    root = pathlib.Path.home()/'Library/Application Support/com.developerchen.voiddisplay'
    def digest(path):
        if path.is_symlink():
            raise ValueError("ambiguous configuration")
        try:
            return hashlib.sha256(path.read_bytes()).digest()
        except FileNotFoundError:
            return None
    return [digest(root / name) for name in ('virtual-displays.json','display-share-id-mappings.json','external-display-enhancements.json')]
def verify(serial):
    subprocess.run(['scripts/dev/verify_display_host.sh','--validate-host',host], check=True,timeout=15)
    subprocess.run([driver, '--check-serial', str(serial)], check=True,timeout=15)
def wait_for_displays(expected):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        actual = inspect()
        if actual == expected:
            return actual
        time.sleep(.1)
    raise AssertionError(f'Display set or surviving mode changed: expected {expected}, actual {actual}')
def request(hidpi=False, hz=60, large=False, serial=4000932):
    return dict(name='VoidDisplay native acceptance', serialNumber=serial, colorMode='sRGB', automaticHiDPI=False,
                timing=dict(rotation=0, refreshDeadline=0), displayInfo={},
                physicalSize=[531, 299] if large else [310, 174],
                maximumPixelDimensions=dict(width=3840 if hidpi else 1920, height=2160 if hidpi else 1080),
                modes=[dict(width=1920, height=1080, refreshRate=hz, isHiDPI=hidpi)])
def check_ready(ready, hidpi, hz, expected_others):
    assert 'ready' in ready, ready
    display_id = ready['ready']['displayID']
    displays = inspect()
    actual = next(d for d in displays if d['displayID'] == display_id)
    if (actual['vendor'], actual['product'], actual['serial']) != (0x3456, 0x1234, 4000932):
        raise ValueError('Unexpected display identity')
    assert (actual['width'], actual['height']) == (1920, 1080), actual
    assert (actual['pixelWidth'], actual['pixelHeight']) == ((3840, 2160) if hidpi else (1920, 1080)), actual
    assert round(actual['refreshRate']) == round(hz), actual
    others = [d for d in displays if d['displayID'] != display_id]
    assert others == expected_others, dict(expected_others=expected_others, actual_others=others)
    return actual
def host_request(settings):
    return dict(descriptor=settings, preservedModes=[])
def start_host(settings):
    verify(settings["serialNumber"])
    child = subprocess.Popen([host], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    children.append(child)
    child.stdin.write(json.dumps(host_request(settings)) + '\n')
    child.stdin.flush()
    return child, line_with_timeout(child)
original = protected()
baseline = initial_displays(inspect)
results = []
children = []
try:
    for hidpi, hz, large, shutdown in [(False, 60, False, 'eof'), (True, 60, False, 'eof'),
                                      (False, 60, False, 'eof'), (False, 59.94, False, 'eof'),
                                      (False, 120, True, 'terminate')]:
        child, ready = start_host(request(hidpi, hz, large))
        actual = check_ready(ready, hidpi, hz, baseline)
        start = time.monotonic()
        if shutdown == 'terminate':
            child.terminate()
        child.stdin.close()
        child.wait(timeout=5)
        if shutdown == 'eof':
            assert child.returncode == 0, child.returncode
        wait_for_displays(baseline)
        results.append(dict(hidpi=hidpi, hz=hz, shutdown=shutdown, host_pid=child.pid, child_exit=child.returncode, actual=actual,
                            cleanup_seconds=round(time.monotonic()-start, 3)))
    # The intermediate parent exits without shutting down its child explicitly.
    verify(4000932)
    parent_code = '''import json, subprocess, sys
from display_host_response import line_with_timeout
child = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
child.stdin.write(sys.stdin.readline()); child.stdin.flush()
print(json.dumps(dict(host=child.pid, response=line_with_timeout(child))), flush=True)
sys.stdin.readline()
'''
    parent = subprocess.Popen([sys.executable, '-B', '-c', parent_code, host], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    children.append(parent)
    parent.stdin.write(json.dumps(host_request(request())) + '\n'); parent.stdin.flush()
    message = line_with_timeout(parent)
    if not processes.owns(message['host']):
        raise RuntimeError("Parent launched an unverified host")
    actual = check_ready(message['response'], False, 60, baseline)
    start = time.monotonic()
    parent.stdin.close()
    if parent.wait(timeout=5) != 0:
        raise RuntimeError("Intermediate parent failed")
    processes.wait_empty()
    wait_for_displays(baseline)
    results.append(dict(shutdown='parent_exit', host_pid=message['host'], host_exited=True, actual=actual, cleanup_seconds=round(time.monotonic()-start, 3)))
    if protected() != original:
        raise ValueError("Configuration changed")
    subprocess.run([driver,host,str(out/'native-driver-acceptance.json')], check=True,timeout=240)
    processes.wait_empty()
    if inspect() != baseline or protected() != original:
        raise ValueError("Driver cleanup not verified")
finally:
    # Keep the first functional exception and attempt every readback even if one
    # cleanup step fails. The shell holds both locks until this process exits.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    failure = sys.exc_info()[0]
    errors = []
    def cleanup_step(name, action):
        try:
            return action()
        except Exception as error:
            errors.append(name + '_' + type(error).__name__)
    for child in children:
        cleanup_step('child_exit', lambda: reap(child))
    cleanup_step('descendant_exit', processes.reap_remaining)
    exited = not errors
    final = cleanup_step('peer_modes', lambda: wait_for_displays(baseline))
    if final is None:
        final = cleanup_step('display_readback', inspect)
    def primary(displays):
        main = next(d for d in displays if d['isMain'])
        return main['vendor'], main['product'], main['serial']
    cleanup = dict(before_count=len(baseline), after_count=len(final) if final else None,
                   resources_released=exited and final is not None and not any(d['serial'] in (4000932,4000933) for d in final),
                   configuration_unchanged=cleanup_step('configuration', protected)==original,
                   count_unchanged=final is not None and len(baseline)==len(final),
                   primary_unchanged=final is not None and primary(baseline)==primary(final))
    report = dict(scenarios=results, failure=failure.__name__ if failure else None,
                  processes_exited=exited, cleanup=cleanup, cleanup_errors=errors)
    (out / 'native-acceptance.json').write_text(json.dumps(report,indent=2))
if errors or not all(cleanup.values()):
    raise RuntimeError("Incomplete desktop cleanup")
print(f'Native display host acceptance: {len(results)}/6 passed.')
PY
