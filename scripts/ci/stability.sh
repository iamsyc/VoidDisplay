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

cd "$ROOT_DIR"

ITERATIONS=""

while [[ $# -gt 0 ]]; do
	case "$1" in
	--iterations)
		[[ $# -ge 2 ]] || die "--iterations requires a count."
		ITERATIONS="$2"
		shift 2
		;;
	--out-dir)
		OUT_DIR="$(normalize_path "$2")"
		shift 2
		;;
	*)
		die "Unknown argument: $1"
		;;
	esac
done

[[ "$ITERATIONS" =~ ^([1-9][0-9]?|100)$ ]] || die "Manual stress testing requires --iterations <1-100>."

require_command python3 awk go jq node swift tee rg
OUT_DIR="${OUT_DIR:-$(make_artifact_dir ci-stability)}"
SWIFT_FILTER="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --stability-filter)"
mkdir -p "$OUT_DIR/swift"
summary_path="$OUT_DIR/stability-summary.json"
go_log="$OUT_DIR/go-race.log"
rm -f -- "$summary_path" "$go_log"
while IFS= read -r -d '' stale_iteration_log; do
	rm -f -- "$stale_iteration_log"
done < <(/usr/bin/find "$OUT_DIR/swift" -type f \( -name 'iteration-*.log' -o -name 'round-*.json' \) -print0)

select_required_xcode

swift_test_count=0
run="$(uuidgen)"
input="$(node "$TOOL_ROOT/scripts/lib/source_fingerprint.mjs" "$ROOT_DIR")"
scope_key="$(checkpoint_run_fingerprint stability "$input" "$ITERATIONS" "$SELECTED_XCODE_IDENTITY" "$SELECTED_SWIFT_IDENTITY" "$(go version)" "$(node --version)" "$(sw_vers -buildVersion)" "$(uname -m)")"
finish_stability() {
	local status=$?
	trap - EXIT
	if [[ "$status" -ne 0 ]]; then
		checkpoint_record_failure "$scope_key" "stability $run $OUT_DIR"
		write_json_file "$summary_path" --arg run "$run" --argjson iteration "${iteration:-0}" \
			'{status:"failed",run:$run,iteration:$iteration}'
	fi
	exit "$status"
}
trap finish_stability EXIT
write_json_file "$summary_path" --arg run "$run" '{status:"incomplete",run:$run}'

xctest_flag="$(swiftpm_xctest_flag)"
swift_options=(--filter "$SWIFT_FILTER" "$xctest_flag")
for iteration in $(seq 1 "$ITERATIONS"); do
	swift_log="$OUT_DIR/swift/iteration-$iteration.log"
	cases="$(mktemp -d "$OUT_DIR/swift/round-$iteration.XXXXXX")"
	set +e
	python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" swift test --xunit-output "$cases/tests.xml" "${swift_options[@]}" 2>&1 | tee "$swift_log"
	swift_status=${PIPESTATUS[0]}
	set -e

	if [[ "$swift_status" == 124 ]]; then exit 124; fi
	iteration_test_count="$(count_swift_tests "$swift_log")"

	if [[ "$iteration_test_count" -eq 0 ]]; then
		die "Stability iteration $iteration ran zero Swift tests."
	fi
	if [[ "$iteration" -eq 1 ]]; then
		python3 -B "$TOOL_ROOT/scripts/lib/swift_deadline.py" swift test list --skip-build "$xctest_flag" >"$OUT_DIR/swift/discovered.txt"
		swift_options+=(--skip-build)
	fi
	cp "$OUT_DIR/swift/discovered.txt" "$cases/discovered.txt"
	write_json_file "$cases/input.json" --arg fingerprint "$input" --arg run "$run" --argjson iteration "$iteration" --arg raw "$cases" \
		'{run:$run,fingerprint:$fingerprint,iteration:$iteration,raw:$raw}'
	python3 -B "$TOOL_ROOT/scripts/lib/swift_test_results.py" "$cases" >"$cases/swift.json"
	node "$TOOL_ROOT/scripts/lib/test_results.mjs" stability "$cases" "$OUT_DIR/swift/round-$iteration.json" "" "" "$SWIFT_FILTER"
	if [[ "$swift_status" -ne 0 ]]; then
		die "Stability iteration $iteration failed with status $swift_status."
	fi
	scan_build_log_for_diagnostics "Stability iteration $iteration" "$swift_log"
	swift_test_count="$((swift_test_count + iteration_test_count))"
done

set +e
(
	cd "$ROOT_DIR/Tools/VoidDisplayRelay"
	env GOPROXY="${GOPROXY:-https://proxy.golang.org|https://goproxy.cn|direct}" \
		go test -json -race -count "$ITERATIONS" ./...
) >"$go_log"
go_status=$?
set -e

if [[ "$go_status" -ne 0 ]]; then
	die "Relay race stability gate failed with status $go_status."
fi

go_package_count="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --race "$go_log" "$ITERATIONS")"
require_source_tree_unchanged "$input" "stability tests"
if checkpoint_has_failure "$scope_key"; then die "Same-input stability rerun retained for diagnosis only."; fi

write_json_file "$summary_path" \
	--arg status "passed" --arg scope_key "$scope_key" --arg run "$run" --arg fingerprint "$input" \
	--argjson iterations "$ITERATIONS" \
	--argjson swift_test_count "$swift_test_count" \
	--argjson go_package_count "$go_package_count" \
	--arg go_log "$go_log" \
	'{status: $status, scope_key:$scope_key, run:$run, fingerprint:$fingerprint, iterations: $iterations, swift_test_count: $swift_test_count, go_package_count: $go_package_count, go_log: $go_log}'

info "Stability gate passed."
info "Iterations: $ITERATIONS"
info "Swift test executions: $swift_test_count"
info "Go race packages: $go_package_count"
info "Summary: $summary_path"
