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
if [[ "${1:-}" == --qualify-results ]]; then
	# shellcheck source=scripts/lib/xcode.sh
	source "$TOOL_ROOT/scripts/lib/xcode.sh"
	select_required_xcode
	printf '%s\n' "$SELECTED_SWIFT_IDENTITY" "$SELECTED_XCODE_IDENTITY"
	# Keep build products only. SwiftPM checks the package and toolchain on every
	# invocation. The expected failure and both xUnit streams must be fresh.
	identity="$TOOL_ROOT/scripts/ci/fixtures/result-identity"
	mkdir "$fixture/results"
	probe_status=0
	python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" swift test \
		--package-path "$identity" --scratch-path "$ROOT_DIR/.build/result-identity" \
		--jobs 1 --disable-index-store --disable-xctest \
		--filter 'Same/ok' --filter 'Same/parameter' --filter 'Same/skipped' --xunit-output "$fixture/results/probe.xml" >"$fixture/run.log" 2>&1 || probe_status=$?
	if [[ "$probe_status" != 1 ]]; then
		cat "$fixture/run.log" >&2
		if [[ "$probe_status" == 124 ]]; then exit 124; fi
		die "Expected Swift assertion failure, got exit $probe_status."
	fi
	python3 -B "$TOOL_ROOT/scripts/lib/swift_test_results.py" "$fixture/results" >"$fixture/cases.json"
	jq -e 'sort_by(.id) == ([("FilterTests","SecondaryTests") as $m | {id:($m+".Same/ok()"), status:"passed"}, {id:($m+".Same/skipped()"),status:"skipped"}, {id:($m+".Same/parameter(value:)"),status:"failed"}] | sort_by(.id))' "$fixture/cases.json" || {
		cat "$fixture/run.log" >&2
		exit 1
	}
	cat "$fixture/cases.json"
	exit 0
fi
mkdir -p "$fixture/scripts/lib" "$fixture/Tests/FilterTests" "$fixture/Tests/SecondaryTests"
git -C "$fixture" init -q
printf '.build/\n.ai-tmp/\noutput/\nrun.log\n' >"$fixture/.gitignore"
for helper in common artifacts parallel checkpoint; do
	cp "$TOOL_ROOT/scripts/lib/$helper.sh" "$fixture/scripts/lib/$helper.sh"
done
cp "$TOOL_ROOT"/scripts/lib/{swift_deadline.py,swift_test_results.py,test_results.mjs,verification.mjs,integration-tests.json,source_fingerprint.mjs} "$fixture/scripts/lib/"
printf 'select_required_xcode() { SELECTED_XCODE_IDENTITY=Fixture; SELECTED_SWIFT_IDENTITY=Fixture; }\n' >"$fixture/scripts/lib/xcode.sh"
cat >"$fixture/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "FilterFixture", platforms: [.macOS("15.6")], targets: [.testTarget(name: "FilterTests"), .testTarget(name: "SecondaryTests")])
SWIFT
cat >"$fixture/Tests/FilterTests/RequestedSuite.swift" <<'SWIFT'
import Foundation
import Testing
struct RequestedSuite {
    // An exhaustive-only failure must still block a later daily run of the same method.
    @Test func sharedName() { #expect(ProcessInfo.processInfo.environment["VOIDDISPLAY_EXHAUSTIVE_STATES"] == "0") }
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

mkdir -p "$fixture/output/bin"
cat >"$fixture/output/bin/swift" <<'STUB'
#!/bin/bash
if [[ "$1" != test ]]; then exec "$REAL_SWIFT" "$@"; fi
flags="--disable-automatic-resolution --disable-index-store -Xswiftc -driver-batch-count -Xswiftc 3"
[[ " $* " == *" $flags "* ]] || exit 95
if [[ "$2" == list ]]; then
    if [[ "$EXPECT_PROFILE" == 1 ]]; then
        [[ "$LLVM_PROFILE_FILE" == "$ROOT_DIR/output/cases."*/discovery-%p.profraw ]] || exit 96
    else
        [[ "$LLVM_PROFILE_FILE" == "$ORIGINAL_PROFILE" ]] || exit 97
    fi
fi
# This two-module fixture needs no parallel compilation.
if [[ ! -f "$ROOT_DIR/output/discovered.txt" ]]; then
	if [[ "$2" == list ]]; then exec "$REAL_SWIFT" "$@"; fi
	exec "$REAL_SWIFT" "$@" --jobs 1
fi
if [[ "$FIXTURE_TIMEOUT" == 1 ]]; then
	echo "Test run started."
	exit 124
fi
if [[ "$2" == list ]]; then
	[[ "$*" == "test list --skip-build --disable-xctest $flags" ]] || exit 1
	exec cat "$ROOT_DIR/output/discovered.txt"
fi
[[ "$*" != *--enable-code-coverage* && "$*" == *--disable-xctest* ]] || exit 1
exec "$REAL_SWIFT" "$@" --skip-build
STUB
chmod +x "$fixture/output/bin/swift"
REAL_SWIFT="$(command -v swift)"
run_unit() {
	env ORIGINAL_PROFILE="${LLVM_PROFILE_FILE:-}" ROOT_DIR="$fixture" TOOL_ROOT="$fixture" REAL_SWIFT="$REAL_SWIFT" PATH="$fixture/output/bin:$PATH" \
		"$TOOL_ROOT/scripts/ci/unit.sh" --out-dir "$fixture/output" "$@"
}

EXPECT_PROFILE=1 run_unit --enable-code-coverage YES --filter '(?:RequestedSuite)/sharedName' >"$fixture/run.log" 2>&1 || {
	cat "$fixture/run.log" >&2
	exit 1
}
jq -e --arg digest "$(/sbin/sha256 -q <"$fixture/output/coverage.json")" \
	'.status == "passed" and .swift_test_count == 1 and .javascript_tests_enabled == false and .go_tests_enabled == false and .coverage_sha256 == $digest' \
	"$fixture/output/unit-summary.json" >/dev/null
# Even filtered execution must retain both the selected and the uncovered product.
jq -e '[.data[].files[]] |
    (map(select(.filename | endswith("/FilterTests/RequestedSuite.swift"))) | length == 1 and .[0].summary.lines.covered > 0) and
    (map(select(.filename | endswith("/SecondaryTests/SecondaryTests.swift"))) | length == 1 and .[0].summary.lines.covered == 0)' \
	"$fixture/output/coverage.json" >/dev/null || die "Missing or duplicated SwiftPM coverage products."

if run_unit --filter 'MissingSuite/sharedName' >"$fixture/run.log" 2>&1; then
	die "A filter with a missing suite ran a different suite."
fi
jq -e '.status == "failed" and .reason == "swiftpm_zero_tests" and .swift_test_count == 0' \
	"$fixture/output/unit-summary.json" >/dev/null

run_unit --filter '(RequestedSuite|SecondarySuite)' >"$fixture/run.log" 2>&1
jq -e '.status == "passed" and .swift_test_count == 3' "$fixture/output/unit-summary.json" >/dev/null
# Only this private fixture stays immutable until the synthetic-stream section.
# Keep the real instrumented and plain builds separate. Re-run SwiftPM for every
# selector, using the plain build and its independent discovery from this run.
discovery="$(jq -er .raw "$fixture/output/unit-summary.json")/discovered.txt"
cp "$discovery" "$fixture/output/discovered.txt"
run_unit --filter 'RequestedSuite' --filter 'SecondarySuite' >"$fixture/run.log" 2>&1
jq -e '.status == "passed" and .swift_test_count == 3' "$fixture/output/unit-summary.json" >/dev/null
# Preserve a successful checkpoint predating a targeted, entered timeout.
cp "$fixture/output/test-results.json" "$fixture/output/prior.json"
key="$(jq -r .case_key "$fixture/output/unit-summary.json")"
if FIXTURE_TIMEOUT=1 run_unit --filter 'SecondarySuite/secondaryName' >"$fixture/run.log" 2>&1; then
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
VOIDDISPLAY_EXHAUSTIVE_STATES=1 run_unit --filter 'RequestedSuite' >"$fixture/run.log" 2>&1 ||
	die "An invalid selector tainted tests that passed."
if run_unit --exhaustive-states --filter 'RequestedSuite/sharedName' --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "An exhaustive-only assertion failure was ignored."
fi
jq -e '(.cases|length)==2 and [.cases[]|select(.status=="failed")|.id]==["FilterTests.RequestedSuite/sharedName()"]' "$fixture/output/test-results.json" >/dev/null
run_unit --exhaustive-states --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1 ||
	die "A passing sibling inherited a different method's failure."
expanded_scope="$(jq -er 'select(.exhaustive_states == true) | .scope_key' "$fixture/output/unit-summary.json")"
if VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 run_unit --filter 'RequestedSuite' >"$fixture/run.log" 2>&1; then
	die "A daily suite rerun masked an exhaustive failure."
fi
jq -e '.status=="failed" and .reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null
jq -e 'all(.cases[]; .status=="passed")' "$fixture/output/test-results.json" >/dev/null
if VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 FIXTURE_FAIL_SECOND=1 run_unit --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "Hardware-enabled assertion failure was ignored."
fi
if run_unit --filter 'RequestedSuite/secondName' >"$fixture/run.log" 2>&1; then
	die "Hardware-off rerun masked a failure."
fi
jq -e --arg scope "$expanded_scope" '.reason=="unresolved_prior_failure" and .exhaustive_states == false and .scope_key != $scope' "$fixture/output/unit-summary.json" >/dev/null

# Exercise the real unit wrapper with synthetic streams, never the project suites.
mkdir -p "$fixture/Tools/VoidDisplayRelay"
cat >"$fixture/scripts/lib/verification.mjs" <<'JS'
export const core=[], desktopSafety=["Fixture.Check/passed()"], stability=desktopSafety;
export const integration=["tap/browser","tap/second","go/example","go/example/TestRelay"];
JS
printf 'export {reconcile} from "%s/scripts/lib/verification.mjs";\n' "$TOOL_ROOT" >>"$fixture/scripts/lib/verification.mjs"
cat >"$fixture/output/bin/swift" <<'STUB'
#!/bin/bash
if [[ "$1" != test ]]; then exec "$REAL_SWIFT" "$@"; fi
if [[ "$CHECK_PHASES" == 1 ]]; then
    [[ -s output/go-test.log.seconds ]] || exit 93
fi
if [[ -n "$TRACE_SWIFT" ]]; then echo "$*" >>"$TRACE_SWIFT"; fi
if [[ -f Tests/FilterTests/Mixed.swift ]]; then
    [[ "$*" == *--enable-xctest* ]] || exit 91
else
    [[ "$*" == *--disable-xctest* ]] || exit 92
fi
if [[ "$2" == list ]]; then echo 'Fixture.Check/passed()'; exit 0; fi
[[ "$2" == --xunit-output ]] || exit 1
echo '<testsuite tests="1"><testcase classname="Fixture.Check" name="passed()"/></testsuite>' >"$3"
echo 'Test run with 1 test passed'
if [[ "$*" == *--enable-code-coverage* ]]; then
    mkdir -p .build/debug/codecov .build/debug/Fixture.xctest/Contents/MacOS
    echo 'profile' >.build/debug/codecov/default.profdata
    cp "$0" .build/debug/Fixture.xctest/Contents/MacOS/Fixture
fi
STUB
cat >"$fixture/output/bin/sysctl" <<'STUB'
#!/bin/bash
if [[ "$*" == "-n hw.activecpu" ]]; then echo "${TEST_CPUS:-3}"; else exec /usr/sbin/sysctl "$@"; fi
STUB
cat >"$fixture/output/bin/xcrun" <<'STUB'
#!/bin/bash
[[ "$1 $2" == "llvm-cov export" && "$*" == *"--instr-profile=$ROOT_DIR/.build/debug/codecov/default.profdata"* ]] || exit 1
[[ "$*" == *"--object=$ROOT_DIR/.build/debug/Fixture.xctest/Contents/MacOS/Fixture" && "$*" != *"FilterTests.xctest"* ]] || exit 1
if [[ "$BROKEN" == coverage ]]; then echo '{"type":'; exit 1; fi
echo '{"type":"llvm.coverage.json.export","data":[]}'
STUB
cat >"$fixture/output/bin/node" <<'STUB'
#!/bin/bash
if [[ "$1" != --test ]]; then exec "$REAL_NODE" "$@"; fi
if [[ "$CHECK_PHASES" == 1 && ! -s output/go-test.log.seconds ]]; then exit 95; fi
echo 'TAP version 13'
[[ "$*" == *"--test-isolation=none --test-timeout=10000 --test-reporter=tap"* ]] || exit 95
echo 'ok 1 - browser'
if [[ "$BROKEN" == tap ]]; then exit 1; fi
if [[ "$BROKEN" == omitted ]]; then printf '1..1\n# tests 1\n'; exit 0; fi
printf 'ok 2 - second\n1..2\n# tests 2\n'
STUB
cat >"$fixture/output/bin/go" <<'STUB'
#!/bin/bash
if [[ "$1" == version ]]; then echo 'fixture go'; exit 0; fi
echo 'go: downloading example.com/module v1.0.0' >&2
echo '{"Package":"example","Action":"start"}'
echo '{"Package":"example","Action":"run","Test":"TestRelay"}'
if [[ "$BROKEN" == go ]]; then echo '{"Package":'; exit 1; fi
echo '{"Package":"example","Action":"pass","Test":"TestRelay"}'
if [[ "$*" == *"-race -count 2"* ]]; then
    echo '{"Package":"example","Action":"run","Test":"TestRelay"}'
    echo '{"Package":"example","Action":"pass","Test":"TestRelay"}'
fi
echo '{"Package":"example","Action":"pass"}'
STUB
mkdir -p "$fixture/scripts/ci"
cat >"$fixture/scripts/ci/test_unit_filters.sh" <<'STUB'
#!/bin/bash
[[ "$1" == --qualify-results ]] || exit 1
if [[ "$CHECK_PHASES" == 1 ]]; then
    [[ -s output/go-test.log.seconds ]] || exit 94
fi
echo "Qualification fixture"
[[ "$BROKEN" != qualification ]]
STUB
chmod +x "$fixture/output/bin/"* "$fixture/scripts/ci/test_unit_filters.sh"
(
	REAL_NODE="$(command -v node)"
	export REAL_NODE REAL_SWIFT PATH="$fixture/output/bin:$PATH"
	echo 'import XCTest' >"$fixture/Tests/FilterTests/Mixed.swift"
	rm -f "$fixture/output/"{go,javascript}-test.log.seconds
	TEST_CPUS=10 TRACE_SWIFT="$fixture/output/wide" CHECK_PHASES=1 run_unit --qualify-results >"$fixture/run.log" 2>&1
	grep -q '^test --xunit-output .* --jobs 7$' "$fixture/output/wide"
	grep -qx 'Qualification fixture' "$fixture/output/format.log"
	jq -e '.exhaustive_states == false' "$fixture/output/unit-summary.json" >/dev/null
	default_scope="$(jq -er .scope_key "$fixture/output/unit-summary.json")"
	TEST_CPUS=3 TRACE_SWIFT="$fixture/output/narrow" run_unit --qualify-results --exhaustive-states >"$fixture/run.log" 2>&1
	if grep -q -- '--jobs' "$fixture/output/narrow"; then die "Changed parallelism on a small runner."; fi
	jq -e --arg scope "$default_scope" '.exhaustive_states == true and .scope_key != $scope' "$fixture/output/unit-summary.json" >/dev/null
	rm "$fixture/Tests/FilterTests/Mixed.swift"
	# Exercise only the scheduler with fake Swift and Go streams. A subsequent
	# iteration must rerun tests with the first build and its discovery list.
	env ROOT_DIR="$fixture" TOOL_ROOT="$fixture" TRACE_SWIFT="$fixture/output/commands" \
		"$TOOL_ROOT/scripts/ci/stability.sh" --iterations 2 --out-dir "$fixture/output/repeat" >"$fixture/run.log" 2>&1 || {
		cat "$fixture/run.log" >&2
		exit 1
	}
	awk 'NR==1 {first=($2=="--xunit-output" && !/--skip-build/)}
	     NR==2 {list=($2=="list" && /--skip-build/)}
	     NR==3 {repeat=($2=="--xunit-output" && /--skip-build/)}
	     END {exit !(NR==3 && first && list && repeat)}' "$fixture/output/commands"
	jq -se 'map(.iteration)==[1,2] and all(.[]; (.cases|length)==1 and .errors==[])' \
		"$fixture/output/repeat/swift/"round-*.json >/dev/null
	if BROKEN=coverage run_unit --enable-code-coverage YES >"$fixture/run.log" 2>&1; then
		die "Accepted an incomplete LLVM export."
	fi
	jq -e '.reason=="coverage_export_failed"' "$fixture/output/unit-summary.json" >/dev/null
	[[ ! -e "$fixture/output/coverage.json" ]] || die "Published stale or incomplete coverage."
	if BROKEN=qualification run_unit --qualify-results >"$fixture/run.log" 2>&1; then
		die "Accepted a failure of Swift test identity qualification."
	fi
	jq -e '.status=="failed" and .reason=="swiftpm_qualification_failed"' "$fixture/output/unit-summary.json" >/dev/null
	echo omitted >"$fixture/input"
	if BROKEN=omitted run_unit >"$fixture/run.log" 2>&1; then die "Accepted a self-consistent partial TAP plan"; fi
	key="$(jq -er .case_key "$fixture/output/unit-summary.json")"
	jq -e '.failed==["tap/second"] and .incomplete==[] and .swift_scope==null' \
		"$fixture/.ai-tmp/test-evidence/unit/failures/$key"/*.json >/dev/null
	if run_unit --go-race >"$fixture/run.log" 2>&1; then die "Rerun hid missing browser test"; fi
	jq -e '.reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null
	for stream in tap go; do
		echo "$stream" >"$fixture/input"
		if BROKEN="$stream" run_unit >"$fixture/run.log" 2>&1; then die "Accepted truncated $stream"; fi
		# A failed first phase still has to execute Swift and collect fresh evidence.
		jq -e '.swift_test_count==1 and .status=="failed"' "$fixture/output/unit-summary.json" >/dev/null
		key="$(jq -er .case_key "$fixture/output/unit-summary.json")"
		jq -e --arg name "$stream" '.incomplete==[$name] and .failed==[] and .swift_scope==null' \
			"$fixture/.ai-tmp/test-evidence/unit/failures/$key"/*.json >/dev/null
		run_unit --filter 'Check/passed' >"$fixture/run.log" 2>&1 || die "Unrelated Swift check blocked by $stream"
		if run_unit --enable-code-coverage YES --go-race >"$fixture/run.log" 2>&1; then die "Options hid $stream failure"; fi
		jq -e '.reason=="unresolved_prior_failure"' "$fixture/output/unit-summary.json" >/dev/null
		jq -e '.errors==[]' "$fixture/output/test-results.json" >/dev/null
	done
)
env -u PYTHONOPTIMIZE PYTHONPATH="$TOOL_ROOT/scripts/lib" python3 -B - "$fixture/output/lock" <<'PY'
import fcntl, os, sys, time
from pathlib import Path
from xml.etree.ElementTree import ParseError
from swift_deadline import run
from swift_test_results import read_cases

# Both xUnit siblings belong to the same run. An invalid file must invalidate
# the entire result, even if the other file contains passing methods.
xml = Path(sys.argv[1]).parent / "xunit"
xml.mkdir()
passed = '<testsuite tests="1"><testcase classname="First.Check" name="ok()"/></testsuite>'
(xml / "tests.xml").write_text(passed)
second = xml / "tests2.xml"
second.write_text('<testsuites><testsuite tests="1" skipped="1">'
                  '<testcase classname="Other.Check" name="ok()"><skipped/></testcase>'
                  '<testcase classname="Other.Check" name="bad()"><error/></testcase>'
                  '</testsuite></testsuites>')
assert read_cases(xml) == [
    {"id": "First.Check/ok()", "status": "passed"},
    {"id": "Other.Check/ok()", "status": "skipped"},
    {"id": "Other.Check/bad()", "status": "failed"},
]
for bad in ["", passed[:-1], '<!DOCTYPE testsuite>' + passed,
            passed.replace('tests="1"', 'tests="2"'), passed.replace("First.Check", ""),
            passed.replace("</testsuite>", "<failure/></testsuite>")]:
    second.write_text(bad)
    try:
        read_cases(xml)
    except (ValueError, ParseError):
        continue
    raise AssertionError("Accepted invalid xUnit data")

# Reap a worker that exits on TERM before signalling an empty process group.
assert run([sys.executable, "-c", "import time; time.sleep(10)"], 0.2, 0.2) == 124
# The harness must terminate a hung child even if it ignores SIGTERM.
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
