#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"

require_command jq mktemp swift python3
mkdir -p "$AI_TMP_DIR"
fixture="$(mktemp -d "$AI_TMP_DIR/unit-filters.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/scripts/lib" "$fixture/Tests/FilterTests" "$fixture/Tests/SecondaryTests"
if [[ "${1:-}" == --qualify-results ]]; then
	# shellcheck source=scripts/lib/xcode.sh
	source "$TOOL_ROOT/scripts/lib/xcode.sh"
	select_required_xcode
	swift --version
	xcodebuild -version
	cat >"$fixture/Package.swift" <<'SWIFT'
// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Identity", platforms: [.macOS("15.6")],
                      targets: [.testTarget(name: "FilterTests"), .testTarget(name: "SecondaryTests")])
SWIFT
	for module in FilterTests SecondaryTests; do
		cat >"$fixture/Tests/$module/Identity.swift" <<'SWIFT'
import Testing
struct Same {
    @Test func ok() {}
    @Test(.disabled("qualification")) func skipped() {}
    @Test(arguments: [true, false]) func parameter(value: Bool) { #expect(value) }
}
SWIFT
	done
	mkdir "$fixture/results"
	probe_status=0
	python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" swift test --package-path "$fixture" --filter 'Same/ok' --filter 'Same/parameter' --filter 'Same/skipped' --xunit-output "$fixture/results/probe.xml" >"$fixture/run.log" 2>&1 || probe_status=$?
	if [[ "$probe_status" != 1 ]]; then
		cat "$fixture/run.log" >&2
		if [[ "$probe_status" == 124 ]]; then exit 124; fi
		die "Expected Swift assertion failure, got exit $probe_status."
	fi
	swift "$TOOL_ROOT/scripts/lib/SwiftTestResults.swift" "$fixture/results" >"$fixture/cases.json"
	jq -e 'sort_by(.id) == ([("FilterTests","SecondaryTests") as $m | {id:($m+".Same/ok()"), status:"passed"}, {id:($m+".Same/skipped()"),status:"skipped"}, {id:($m+".Same/parameter(value:)"),status:"failed"}] | sort_by(.id))' "$fixture/cases.json" || {
		cat "$fixture/run.log" >&2
		exit 1
	}
	cat "$fixture/cases.json"
	exit 0
fi
git -C "$fixture" init -q
printf '.build/\n.ai-tmp/\noutput/\nrun.log\n' >"$fixture/.gitignore"
for helper in common artifacts parallel checkpoint; do
	cp "$TOOL_ROOT/scripts/lib/$helper.sh" "$fixture/scripts/lib/$helper.sh"
done
cp "$TOOL_ROOT"/scripts/lib/{swift_deadline.py,SwiftTestResults.swift,test_results.mjs,verification.mjs,source_fingerprint.mjs} "$fixture/scripts/lib/"
printf 'select_required_xcode() { :; }\n' >"$fixture/scripts/lib/xcode.sh"
cat >"$fixture/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "FilterFixture", platforms: [.macOS("15.6")], targets: [.testTarget(name: "FilterTests"), .testTarget(name: "SecondaryTests")])
SWIFT
cat >"$fixture/Tests/FilterTests/RequestedSuite.swift" <<'SWIFT'
import Foundation
import Testing
struct RequestedSuite {
    @Test func sharedName() { #expect(ProcessInfo.processInfo.environment["FIXTURE_FAIL_SHARED"] != "1") }
    @Test func secondName() { #expect(ProcessInfo.processInfo.environment["FIXTURE_FAIL_SECOND"] != "1") }
}
struct UnrelatedSuite {
    @Test func sharedName() { #expect(ProcessInfo.processInfo.environment["FIXTURE_ALL"] == "1") }
}
SWIFT

cat >"$fixture/Tests/SecondaryTests/SecondaryTests.swift" <<'SWIFT'
import Testing
struct SecondarySuite {
    @Test func secondaryName() { #expect(true) }
}
SWIFT

run_unit() {
	env ROOT_DIR="$fixture" TOOL_ROOT="$fixture" \
		"$TOOL_ROOT/scripts/ci/unit.sh" --out-dir "$fixture/output" "$@"
}

run_unit --filter '(?:RequestedSuite)/sharedName' >"$fixture/run.log" 2>&1
jq -e '.status == "passed" and .swift_test_count == 1 and .javascript_tests_enabled == false and .go_tests_enabled == false' "$fixture/output/unit-summary.json" >/dev/null

if run_unit --filter 'MissingSuite/sharedName' >"$fixture/run.log" 2>&1; then
	die "A filter with a missing suite ran a different suite."
fi
jq -e '.status == "failed" and .reason == "swiftpm_zero_tests" and .swift_test_count == 0' \
	"$fixture/output/unit-summary.json" >/dev/null

run_unit --filter 'RequestedSuite' --filter 'SecondarySuite' >"$fixture/run.log" 2>&1
jq -e '.status == "passed" and .swift_test_count == 3' "$fixture/output/unit-summary.json" >/dev/null
# Preserve a successful checkpoint predating a targeted, entered timeout.
cp "$fixture/output/test-results.json" "$fixture/output/prior.json"
key="$(jq -r .case_key "$fixture/output/unit-summary.json")"
mkdir "$fixture/output/bin"
cat >"$fixture/output/bin/swift" <<'STUB'
#!/bin/bash
if [[ "$1" == test ]]; then
	echo "Test run started."
	exit 124
fi
exec "$REAL_SWIFT" "$@"
STUB
chmod +x "$fixture/output/bin/swift"
if REAL_SWIFT="$(command -v swift)" PATH="$fixture/output/bin:$PATH" run_unit --filter 'SecondarySuite/secondaryName' >"$fixture/run.log" 2>&1; then
	die "Entered timeout ignored."
fi
jq -e '.reason=="swiftpm_timeout"' "$fixture/output/unit-summary.json" >/dev/null
jq -e --slurpfile summary "$fixture/output/unit-summary.json" '.run==$summary[0].run and
    .swift_scope=={entered:true,filters:["SecondarySuite/secondaryName"]}' \
	"$fixture/.ai-tmp/test-evidence/unit/failures/$key"/*.json >/dev/null
(
	# shellcheck source=scripts/lib/checkpoint.sh
	source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
	ROOT_DIR="$fixture"
	checkpoint_unit_unresolved "$key" "$fixture/output/prior.json" || die "Prior checkpoint ignored timeout."
)
for selection in suite all; do
	args=(--filter SecondarySuite)
	if [[ "$selection" == all ]]; then args=(--swift-only); fi
	if FIXTURE_ALL=1 VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 run_unit "${args[@]}" >"$fixture/run.log" 2>&1; then
		die "Broader rerun masked an entered timeout."
	fi
	jq -e '.reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null || {
		cat "$fixture/run.log" >&2
		exit 1
	}
done
if run_unit --filter RequestedSuite --filter MissingSuite >"$fixture/run.log" 2>&1; then
	die "A matching filter hid another empty filter."
fi
jq -e 'any(.errors[]; .id=="MissingSuite" and .reason=="selector_not_found")' "$fixture/output/test-results.json" >/dev/null
run_unit --filter 'RequestedSuite' >"$fixture/run.log" 2>&1 ||
	die "An invalid selector tainted tests that passed."
if FIXTURE_FAIL_SHARED=1 run_unit --filter 'RequestedSuite/sharedName' --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "A controlled assertion failure was ignored."
fi
jq -e '(.cases|length)==2 and [.cases[]|select(.status=="failed")|.id]==["FilterTests.RequestedSuite/sharedName()"]' "$fixture/output/test-results.json" >/dev/null
run_unit --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1 ||
	die "A passing sibling inherited a different method's failure."
if VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 run_unit --filter 'RequestedSuite' >"$fixture/run.log" 2>&1; then
	die "A suite rerun masked a targeted failure."
fi
jq -e '.status=="failed" and .reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null
jq -e 'all(.cases[]; .status=="passed")' "$fixture/output/test-results.json" >/dev/null
if VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 FIXTURE_FAIL_SECOND=1 run_unit --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "Hardware-enabled assertion failure was ignored."
fi
if run_unit --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "Hardware-off rerun masked a failure."
fi
jq -e '.reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null

# Exercise the real unit wrapper with synthetic streams, never the project suites.
mkdir -p "$fixture/Tools/VoidDisplayRelay"
cat >"$fixture/scripts/lib/verification.mjs" <<'JS'
export const core=[], desktopSafety=["Fixture.Check/passed()"], stability=[];
export const integration=["tap/browser","go/example","go/example/TestRelay"];
JS
printf 'export {reconcile} from "%s/scripts/lib/verification.mjs";\n' "$TOOL_ROOT" >>"$fixture/scripts/lib/verification.mjs"
cat >"$fixture/output/bin/swift" <<'STUB'
#!/bin/bash
if [[ "$1" != test ]]; then exec "$REAL_SWIFT" "$@"; fi
if [[ "$2" == list ]]; then echo 'Fixture.Check/passed()'; exit 0; fi
[[ "$2" == --xunit-output ]] || exit 1
echo '<testsuite tests="1"><testcase classname="Fixture.Check" name="passed()"/></testsuite>' >"$3"
echo 'Test run with 1 test passed'
if [[ "$*" == *--enable-code-coverage* ]]; then
    mkdir -p .build/debug/codecov
    echo '{}' >.build/debug/codecov/VoidDisplay.json
fi
STUB
cat >"$fixture/output/bin/node" <<'STUB'
#!/bin/bash
if [[ "$1" != --test ]]; then exec "$REAL_NODE" "$@"; fi
echo 'TAP version 13'
echo 'ok 1 - browser'
if [[ "$BROKEN" == tap ]]; then exit 1; fi
printf '1..1\n# tests 1\n'
STUB
cat >"$fixture/output/bin/go" <<'STUB'
#!/bin/bash
if [[ "$1" == version ]]; then echo 'fixture go'; exit 0; fi
echo 'go: downloading example.com/module v1.0.0' >&2
echo '{"Package":"example","Action":"start"}'
echo '{"Package":"example","Action":"run","Test":"TestRelay"}'
if [[ "$BROKEN" == go ]]; then echo '{"Package":'; exit 1; fi
echo '{"Package":"example","Action":"pass","Test":"TestRelay"}'
echo '{"Package":"example","Action":"pass"}'
STUB
chmod +x "$fixture/output/bin/"*
(
	REAL_NODE="$(command -v node)"
	REAL_SWIFT="$(command -v swift)"
	export REAL_NODE REAL_SWIFT PATH="$fixture/output/bin:$PATH"
	for stream in tap go; do
		echo "$stream" >"$fixture/input"
		if BROKEN="$stream" run_unit >"$fixture/run.log" 2>&1; then die "Accepted truncated $stream"; fi
		key="$(jq -er .case_key "$fixture/output/unit-summary.json")"
		jq -e --arg name "$stream" '.incomplete==[$name] and .failed==[] and .swift_scope==null' \
			"$fixture/.ai-tmp/test-evidence/unit/failures/$key"/*.json >/dev/null
		run_unit --filter 'Check/passed' >"$fixture/run.log" 2>&1 || die "Unrelated Swift check blocked by $stream"
		if run_unit --enable-code-coverage YES --go-race >"$fixture/run.log" 2>&1; then die "Options hid $stream failure"; fi
		jq -e '.reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null
		jq -e '.errors==[]' "$fixture/output/test-results.json" >/dev/null
	done
)
# The harness must terminate a hung child even if it ignores SIGTERM.
env -u PYTHONOPTIMIZE PYTHONPATH="$TOOL_ROOT/scripts/lib" python3 -B - "$fixture/output/lock" <<'PY'
import fcntl, os, sys, time
from swift_deadline import run
assert run([sys.executable, "-c", "import time; time.sleep(0.2)"], 3, 0.1) == 0
assert run([sys.executable, "-c", """
import fcntl, os, signal, sys, time
lock = open(sys.argv[1], "w")
fcntl.flock(lock, fcntl.LOCK_EX)
print(os.getpid(), file=lock, flush=True)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
if os.fork() == 0:
    print(os.getpid(), file=lock, flush=True)
    print('Build complete!', flush=True)
    time.sleep(10)
else:
    os.wait()
""", sys.argv[1]], 4, 0.2) == 124
with open(sys.argv[1]) as lock:
    pids = set(map(int, lock))
    assert len(pids) == 2
    for _ in range(100):
        for pid in pids.copy():
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                pids.remove(pid)
        if not pids:
            break
        time.sleep(0.02)
    assert not pids, pids
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
PY
info "Unit filter and deadline fixtures passed."
