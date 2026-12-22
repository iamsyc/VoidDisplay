#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/checkpoint.sh
source "$TOOL_ROOT/scripts/lib/checkpoint.sh"

cd "$ROOT_DIR"

OUT_DIR="${OUT_DIR:-$(make_artifact_dir ci-coverage)}"

unit_dir=""
while [[ $# -gt 0 ]]; do
	case "$1" in
	--from-unit)
		unit_dir="$(normalize_path "$2")"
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

mkdir -p "$OUT_DIR"
require_command node git jq
fingerprints="$(source_tree_fingerprint all unit)"
read -r source_fingerprint unit_input <<<"$fingerprints"
coverage_complete="false"
coverage_failed() {
	local status=$?
	trap - EXIT
	if [[ "$coverage_complete" != "true" ]]; then
		write_json_file "$OUT_DIR/coverage-summary.json" '{status: "failed", reason: "coverage_gate_failed"}' || true
	fi
	exit "$status"
}
trap coverage_failed EXIT
write_json_file "$OUT_DIR/coverage-summary.json" '{status: "running", reason: "in_progress"}'
from_unit=false
if [[ -z "$unit_dir" ]]; then
	unit_dir="$OUT_DIR/unit"
	env ROOT_DIR="$ROOT_DIR" TOOL_ROOT="$TOOL_ROOT" "$TOOL_ROOT/scripts/ci/unit.sh" \
		--enable-code-coverage YES --swift-only --out-dir "$unit_dir"
else
	from_unit=true
fi
require_source_tree_unchanged "$source_fingerprint" "coverage tests"
exec 9>>"$unit_dir/.unit.lock"
/usr/bin/lockf -s -t 0 9 || exit 75
if [[ "$from_unit" == true ]] && ! jq -e '.mode=="full"' "$unit_dir/test-results.json" >/dev/null; then
	die "Coverage requires unfiltered unit evidence."
fi
coverage_export="$unit_dir/coverage.json"
[[ -s "$coverage_export" ]] || die "Missing SwiftPM coverage export."
jq -e --arg input "$unit_input" \
	--arg digest "$(sha256_digest "$coverage_export")" \
	--slurpfile actual "$unit_dir/test-results.json" \
	'.status=="passed" and .run!=null and .run==$actual[0].run and .fingerprint==$input and .coverage_sha256==$digest and
    ($actual[0] | .fingerprint==$input and .coverage=="YES" and .filters==[] and .errors==[])' \
	"$unit_dir/unit-summary.json" >/dev/null || die "Missing, stale or altered coverage evidence."
baseline_dir="$ROOT_DIR/.ai-tmp/test-evidence/coverage/all-targets"
mkdir -p "$baseline_dir"
if ! node "$TOOL_ROOT/scripts/lib/coverage_report.mjs" \
	"$coverage_export" "$ROOT_DIR" "$baseline_dir/latest.json" "$OUT_DIR/coverage-report" "$(git rev-parse HEAD)" "$source_fingerprint" "$unit_dir/unit-summary.json"; then
	write_json_file "$OUT_DIR/coverage-summary.json" \
		'{status: "failed", reason: "coverage_report_failed"}'
	die "Coverage output is missing or invalid."
fi
require_source_tree_unchanged "$source_fingerprint" "coverage report"
write_json_file "$OUT_DIR/coverage-summary.json" \
	--slurpfile unit "$unit_dir/unit-summary.json" \
	--arg coverage_dir "$unit_dir" \
	--arg report_path "$OUT_DIR/coverage-report.json" \
	--arg baseline_revision "$(jq -r '.baseline_revision // ""' "$OUT_DIR/coverage-report.json")" \
	'{unit:($unit[0]|{run,coverage_sha256}),status: "passed", reason: "passed", coverage_dir: $coverage_dir, report_path: $report_path, baseline_revision: $baseline_revision}'
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
	cat "$OUT_DIR/coverage-report.md" >>"$GITHUB_STEP_SUMMARY"
fi
cp "$OUT_DIR/coverage-report.json" "$baseline_dir/latest.$$.json"
mv "$baseline_dir/latest.$$.json" "$baseline_dir/latest.json"
coverage_complete="true"
info "Coverage gate passed."
info "Report: $OUT_DIR/coverage-report.md"
