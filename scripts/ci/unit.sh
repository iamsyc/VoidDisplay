#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/checkpoint.sh
source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/parallel.sh
source "$TOOL_ROOT/scripts/lib/parallel.sh"

cd "$ROOT_DIR"

require_command python3 jq rg xcodebuild swift awk node
select_required_xcode

OUT_DIR="${OUT_DIR:-$(make_artifact_dir ci-unit)}"
SWIFT_LOG="${SWIFT_LOG:-$OUT_DIR/swift-test.log}"
JAVASCRIPT_LOG="${JAVASCRIPT_LOG:-$OUT_DIR/javascript-test.log}"
GO_LOG="${GO_LOG:-$OUT_DIR/go-test.log}"
SUMMARY_PATH="$OUT_DIR/unit-summary.json"
receipt=""
ENABLE_CODE_COVERAGE="${ENABLE_CODE_COVERAGE:-NO}"
SWIFT_FILTERS=()
RUN_JAVASCRIPT_TESTS="true"
RUN_GO_TESTS="true"
GO_RACE=false

while [[ $# -gt 0 ]]; do
	case "$1" in
	--filter)
		SWIFT_FILTERS+=("$2")
		shift 2
		;;
	--enable-code-coverage)
		ENABLE_CODE_COVERAGE="$2"
		shift 2
		;;
	--go-race)
		GO_RACE=true
		shift
		;;
	--swift-only)
		RUN_JAVASCRIPT_TESTS="false"
		RUN_GO_TESTS="false"
		shift
		;;
	--out-dir)
		OUT_DIR="$(normalize_path "$2")"
		SWIFT_LOG="$OUT_DIR/swift-test.log"
		JAVASCRIPT_LOG="$OUT_DIR/javascript-test.log"
		GO_LOG="$OUT_DIR/go-test.log"
		SUMMARY_PATH="$OUT_DIR/unit-summary.json"
		shift 2
		;;
	--receipt)
		receipt="$(normalize_path "$2")"
		shift 2
		;;
	--summary)
		SUMMARY_PATH="$(normalize_path "$2")"
		shift 2
		;;
	*)
		die "Unknown argument: $1"
		;;
	esac
done

# Swift selectors never imply unrelated browser or relay runs.
if [[ "${#SWIFT_FILTERS[@]}" -gt 0 ]]; then
	RUN_JAVASCRIPT_TESTS=false
	RUN_GO_TESTS=false
fi
if [[ "$GO_RACE" == true && "$RUN_GO_TESTS" != true ]]; then
	die "--go-race requires a full unit run."
fi
if [[ "$RUN_GO_TESTS" == "true" ]]; then
	require_command go
fi

# SwiftPM publishes a single export per checkout, even for distinct --out-dir values.
# Hold the descriptor through the copy and hash so another run cannot replace it.
if [[ "$ENABLE_CODE_COVERAGE" == YES ]]; then
	mkdir -p "$ROOT_DIR/.ai-tmp/test-evidence/unit"
	exec 6>>"$ROOT_DIR/.ai-tmp/test-evidence/unit/coverage.lock"
	/usr/bin/lockf -s -t 0 6 || {
		warn "Coverage export is in use by another SwiftPM run."
		exit 75
	}
fi

mkdir -p "$OUT_DIR"
exec 9>>"$OUT_DIR/.unit.lock"
/usr/bin/lockf -s -t 0 9 || {
	warn "Unit output is busy."
	exit 75
}
results_dir="$(mktemp -d "$OUT_DIR/cases.XXXXXX")"
mode=full
if [[ "${#SWIFT_FILTERS[@]}" -gt 0 || "$RUN_GO_TESTS" != true ]]; then mode=targeted; fi
input="$(source_tree_fingerprint unit)"
run_id="$(uuidgen)"
write_json_file "$results_dir/input.json" --arg fingerprint "$input" --arg run "$run_id" \
	--arg swift "$(swift --version)" --arg xcode "$(xcodebuild -version)" --arg coverage "$ENABLE_CODE_COVERAGE" \
	'{fingerprint:$fingerprint,run:$run,swift:$swift,xcode:$xcode,coverage:$coverage}'
case_key="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --case-key "$results_dir/input.json" "$(go version 2>/dev/null || :)" \
	"$(sw_vers -buildVersion)" "$(uname -m)")"
scope_key="$(checkpoint_run_fingerprint "$case_key" "${VOIDDISPLAY_ENCODER_HARDWARE_TESTS:-0}" "$mode" "$ENABLE_CODE_COVERAGE" "$GO_RACE" "$RUN_GO_TESTS" "${SWIFT_FILTERS[@]+"${SWIFT_FILTERS[@]}"}")"
rm -f -- "$SUMMARY_PATH" "$OUT_DIR/test-results.json"
swift_test_count=0
javascript_test_count=0
go_package_count=0
coverage_sha256=""
summary_terminal="false"
integration_started=false
mkdir -p "$(dirname "$SWIFT_LOG")"
: >"$SWIFT_LOG"

write_unit_summary() {
	local status="$1"
	local reason="$2"
	if [[ "$status" == failed && "$reason" != unresolved_prior_failure ]]; then
		for file in "$SWIFT_LOG" "$JAVASCRIPT_LOG" "$GO_LOG" "$OUT_DIR/test-results.json"; do
			if [[ -f "$file" ]]; then cp "$file" "$results_dir/"; fi
		done
		checkpoint_record_failure "$scope_key" "$reason $results_dir"
		local failed='[]' scope=null evidence="$OUT_DIR/test-results.json" other='{"failed":[],"incomplete":[]}'
		if jq -e --arg run "$run_id" '.run==$run and (.cases|type=="array")' "$evidence" >/dev/null 2>&1; then
			failed="$(jq -c '[.errors[]|select((.reason=="failed" or .reason=="skipped") and (.id|test("^(go|tap)/")|not))|.id]' "$evidence")"
		fi
		if [[ "$integration_started" == true ]]; then
			other="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --integration-failures \
				"$JAVASCRIPT_LOG" "$GO_LOG" "${javascript_status:-unknown}" "${go_status:-unknown}")"
		fi
		# Missing or truncated results cannot clear a run that entered Swift tests.
		case "$reason" in
		swiftpm_timeout | swiftpm_failed | interrupted_or_unexpected_failure | incomplete_results)
			if rg -q 'Test run started|Test (Case|Suite) .* started|Test .* started[.]' "$SWIFT_LOG" &&
				! jq -e --arg run "$run_id" --arg reason "$reason" --argjson count "$swift_test_count" '
					[.cases[]|select(.id|test("^(go|tap)/")|not)] as $swift |
					.run==$run and ($swift|length)==$count and $count>0 and
					($reason=="incomplete_results" or any($swift[]; .status=="failed")) and
					all(.errors[]; .reason=="selector_not_found" or .reason=="failed" or .reason=="skipped" or
						(.id|test("^(go|tap)(/|$)")))' "$evidence" >/dev/null 2>&1; then
				scope="$(jq -cn --args '{entered:true,filters:$ARGS.positional}' -- "${SWIFT_FILTERS[@]+"${SWIFT_FILTERS[@]}"}")"
			fi
			;;
		esac
		if [[ "$failed" != '[]' || "$scope" != null ]] || jq -e '(.failed + .incomplete)|length>0' <<<"$other" >/dev/null; then
			write_json_file "$ROOT_DIR/.ai-tmp/test-evidence/unit/failures/$case_key/$run_id.json" \
				--arg run "$run_id" --arg raw "$results_dir" --arg reason "$reason" --argjson failed "$failed" --argjson scope "$scope" \
				--argjson other "$other" \
				'{run:$run,reason:$reason,raw:$raw,failed:($failed+$other.failed),swift_scope:$scope,incomplete:$other.incomplete}'
		fi
	fi

	write_json_file "$SUMMARY_PATH" \
		--arg run "$run_id" --arg status "$status" --arg scope_key "$scope_key" --arg case_key "$case_key" \
		--arg reason "$reason" \
		--argjson swift_test_count "$swift_test_count" \
		--argjson javascript_test_count "$javascript_test_count" \
		--argjson go_package_count "$go_package_count" \
		--argjson go_race "$GO_RACE" --arg coverage_sha256 "$coverage_sha256" \
		--argjson javascript_tests_enabled "$([[ "$RUN_JAVASCRIPT_TESTS" == "true" ]] && printf true || printf false)" \
		--argjson go_tests_enabled "$([[ "$RUN_GO_TESTS" == "true" ]] && printf true || printf false)" \
		--arg mode "$mode" --arg fingerprint "$input" --arg raw "$results_dir" \
		--arg cases "$OUT_DIR/test-results.json" \
		--arg swift_log "$SWIFT_LOG" \
		--arg javascript_log "$JAVASCRIPT_LOG" \
		--arg go_log "$GO_LOG" \
		'{run:$run, status: $status, scope_key:$scope_key, case_key:$case_key, results:$cases, mode:$mode, fingerprint:$fingerprint, raw:$raw, reason: $reason, swift_test_count: $swift_test_count, javascript_test_count: $javascript_test_count, go_package_count: $go_package_count, go_race:$go_race, coverage_sha256:$coverage_sha256, javascript_tests_enabled: $javascript_tests_enabled, go_tests_enabled: $go_tests_enabled, swift_log: $swift_log, javascript_log: $javascript_log, go_log: $go_log}'
	summary_terminal="true"
}

cleanup_unit_gate() {
	local exit_status=$?

	trap - EXIT INT TERM
	parallel_group_cancel
	if [[ "$exit_status" -ne 0 && "$summary_terminal" != "true" ]]; then
		set +e
		write_unit_summary failed interrupted_or_unexpected_failure
	fi
	exit "$exit_status"
}
trap cleanup_unit_gate EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

swift_test_cmd=(swift test --xunit-output "$results_dir/tests.xml")
if [[ "$ENABLE_CODE_COVERAGE" == "YES" ]]; then
	coverage_export="$ROOT_DIR/.build/debug/codecov/VoidDisplay.json"
	rm -f -- "$coverage_export" "$OUT_DIR/coverage.json"
	swift_test_cmd+=(--enable-code-coverage)
fi
if [[ "${#SWIFT_FILTERS[@]}" -gt 0 ]]; then
	for filter in "${SWIFT_FILTERS[@]}"; do
		# Swift Testing also matches the source filename in a test ID.
		if [[ "$filter" =~ ^[[:alnum:]_]+(Tests|Suite)$ ]]; then
			filter="(^$filter\\.|\\.$filter/)"
		fi
		swift_test_cmd+=(--filter "$filter")
	done
fi

run_go_unit_tests() {
	# Keep module downloads and build diagnostics out of the JSON event stream.
	env GOPROXY="${GOPROXY:-https://proxy.golang.org|https://goproxy.cn|direct}" \
		go test -C "$ROOT_DIR/Tools/VoidDisplayRelay" -race="$GO_RACE" -count=1 -json ./... 2>"$results_dir/go-stderr.log"
}

parallel_group_begin
parallel_group_start swift "$SWIFT_LOG" python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" "${swift_test_cmd[@]}"
if [[ "$RUN_JAVASCRIPT_TESTS" == "true" ]]; then
	mkdir -p "$(dirname "$JAVASCRIPT_LOG")" "$(dirname "$GO_LOG")"
	: >"$JAVASCRIPT_LOG"
	: >"$GO_LOG"
	integration_started=true
	parallel_group_start javascript "$JAVASCRIPT_LOG" \
		node --test --test-timeout=10000 --test-reporter=tap "$ROOT_DIR"/Tests/BrowserRuntimeTests/*.test.js
fi
if [[ "$RUN_GO_TESTS" == "true" ]]; then
	parallel_group_start go "$GO_LOG" run_go_unit_tests
fi
parallel_group_wait "unit and integration tests" || true

swift_status="$(parallel_job_status swift)"
javascript_status=0
go_status=0
if [[ "$RUN_JAVASCRIPT_TESTS" == "true" ]]; then
	javascript_status="$(parallel_job_status javascript)"
fi
if [[ "$RUN_GO_TESTS" == "true" ]]; then
	go_status="$(parallel_job_status go)"
	if [[ -s "$results_dir/go-stderr.log" ]]; then cat "$results_dir/go-stderr.log" >&2; fi
fi

if [[ "$swift_status" == 124 ]]; then
	write_unit_summary failed swiftpm_timeout
	die "SwiftPM exceeded its deadline. See $SWIFT_LOG"
fi
swift_test_count="$(count_swift_tests "$SWIFT_LOG")"

if [[ "$swift_test_count" == "0" && "$swift_status" != "0" ]]; then
	write_unit_summary failed swiftpm_failed
	die "SwiftPM failed before recording any tests. See $SWIFT_LOG"
fi
if [[ "$swift_test_count" == "0" ]]; then
	write_unit_summary failed swiftpm_zero_tests
	die "Invalid SwiftPM test run: total test count is 0."
fi
# Discover independently from the xUnit stream, including methods skipped by the runner.
js="" go=""
if [[ "$RUN_GO_TESTS" == true ]]; then
	js="$JAVASCRIPT_LOG"
	go="$GO_LOG"
fi
evidence_ok=false
# A discovery run of an instrumented test executable must not create default.profraw in the source tree.
if LLVM_PROFILE_FILE="$results_dir/discovery-%p.profraw" python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" swift test list --skip-build >"$results_dir/discovered.txt" &&
	swift "$TOOL_ROOT/scripts/lib/SwiftTestResults.swift" "$results_dir" >"$results_dir/swift.json" &&
	node "$TOOL_ROOT/scripts/lib/test_results.mjs" "$mode" "$results_dir" "$OUT_DIR/test-results.json" "$js" "$go" "${SWIFT_FILTERS[@]+"${SWIFT_FILTERS[@]}"}"; then
	evidence_ok=true
fi
if [[ "$swift_status" != "0" ]]; then
	write_unit_summary failed swiftpm_failed
	die "swift test exited with non-zero status: $swift_status"
fi

swift_diagnostics="$(collect_build_log_diagnostics "$SWIFT_LOG")"
if [[ -n "$swift_diagnostics" ]]; then
	printf '%s\n' "$swift_diagnostics" >&2
	write_unit_summary failed swiftpm_diagnostics
	die "swift test log contains compiler/linker diagnostic markers."
fi

if [[ "$RUN_JAVASCRIPT_TESTS" == "true" ]]; then
	javascript_test_count="$(
		awk '/^# tests [0-9]+$/ { total = $3 } END { print total + 0 }' "$JAVASCRIPT_LOG"
	)"
	if [[ "$javascript_test_count" == "0" ]]; then
		write_unit_summary failed javascript_zero_tests
		die "Invalid JavaScript test run: total test count is 0."
	fi
	if [[ "$javascript_status" != "0" ]]; then
		write_unit_summary failed javascript_tests_failed
		die "JavaScript tests exited with non-zero status: $javascript_status"
	fi
fi

if [[ "$RUN_GO_TESTS" == "true" ]]; then
	go_package_count="$(
		jq -s '[.[] | select(.Test == null and (.Action == "pass" or .Action == "skip"))] | length' "$GO_LOG"
	)" || {
		go_package_count=0
		write_unit_summary failed go_incomplete_results
		die "Go JSON stream is incomplete. See $GO_LOG"
	}

	if [[ "$go_package_count" == "0" ]]; then
		write_unit_summary failed go_zero_packages
		die "Invalid Go test run: package count is 0."
	fi
	if [[ "$go_status" != "0" ]]; then
		write_unit_summary failed go_test_failed
		die "go test exited with non-zero status: $go_status"
	fi
fi

if [[ "$evidence_ok" != true ]] || ! jq -e --arg run "$run_id" --argjson expected "$swift_test_count" \
	'.run==$run and ([.cases[]|select(.id|test("^(go|tap)/")|not)]|length==$expected)' "$OUT_DIR/test-results.json" >/dev/null; then
	write_unit_summary failed incomplete_results
	die "Test results are missing, stale, duplicated or incomplete."
fi
if [[ "$ENABLE_CODE_COVERAGE" == YES ]]; then
	[[ -s "$coverage_export" ]] || die "Missing SwiftPM coverage export."
	cp "$coverage_export" "$OUT_DIR/coverage.json"
	coverage_sha256="$(shasum -a 256 <"$OUT_DIR/coverage.json" | awk '{print $1}')"
fi
require_source_tree_unchanged "$input" "unit tests" unit
if checkpoint_unit_unresolved "$case_key" "$OUT_DIR/test-results.json" "$scope_key"; then
	write_unit_summary failed unresolved_prior_failure
	die "Same-input unit rerun retained for diagnosis only."
fi
write_unit_summary passed passed
if jq -e '.hasSafety' "$OUT_DIR/test-results.json" >/dev/null; then
	write_json_file "$ROOT_DIR/.ai-tmp/test-evidence/unit/desktop/$case_key.json" \
		--arg digest "$(shasum -a 256 <"$OUT_DIR/test-results.json" | awk '{print $1}')" \
		--slurpfile unit "$SUMMARY_PATH" '$unit[0] | {run,case_key,scope_key,fingerprint,results,digest:$digest}'
fi
if [[ -n "$receipt" ]]; then
	jq '{run,coverage_sha256}' "$SUMMARY_PATH" >"$receipt"
fi

info "Unit gate passed."
info "Swift tests: $swift_test_count"
info "JavaScript tests: $javascript_test_count"
info "Go packages: $go_package_count"
info "Summary: $SUMMARY_PATH"
info "Artifacts: $OUT_DIR"
