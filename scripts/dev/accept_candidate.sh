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
# shellcheck source=scripts/lib/ui_test_session.sh
source "$TOOL_ROOT/scripts/lib/ui_test_session.sh"
# shellcheck source=scripts/lib/signed_runtime.sh
source "$TOOL_ROOT/scripts/lib/signed_runtime.sh"

cd "$ROOT_DIR"
umask 077
require_repository_tool_root "Candidate acceptance"
require_xcode_build_environment
[[ "${GITHUB_ACTIONS:-false}" != true && -z "${VOIDDISPLAY_UI_SESSION_FIXTURE_MODE:-}" ]] || die "Local desktop only."
plan_only=false
base=""
media_reference=""
focus=""
destination="platform=macOS,arch=$(uname -m)"
root="$AI_TMP_DIR/candidate"
while [[ $# -gt 0 ]]; do
	case "$1" in
	--plan-only)
		plan_only=true
		shift
		;;
	--out-dir)
		root="$(normalize_path "$2")"
		shift 2
		;;
	--destination)
		destination="$2"
		shift 2
		;;
	--stage)
		case "$2" in desktop | single | dual | sharing | media | native) focus="$2" ;; *) die "Unknown supplemental stage: $2" ;; esac
		shift 2
		;;
	--media-reference)
		media_reference="$2"
		shift 2
		;;
	--base)
		base="$2"
		shift 2
		;;
	*) die "Usage: scripts/dev/accept_candidate.sh [--plan-only] [--stage desktop|single|dual|sharing|media|native] [--base <tag-or-commit>] [--media-reference <commit|measured:run-directory>] [--out-dir <directory>] [--destination <destination>]" ;;
	esac
done
unset MAX_ATTEMPTS UI_TEST_EVIDENCE_ROOT SWIFT_LOG JAVASCRIPT_LOG GO_LOG ENABLE_CODE_COVERAGE OUT_DIR
unset VOIDDISPLAY_SIGNED_ROOT VOIDDISPLAY_SIGNED_TOKEN VOIDDISPLAY_BASELINE_ROOT VOIDDISPLAY_BASELINE_TOKEN
unset VOIDDISPLAY_UI_SESSION_TOKEN VOIDDISPLAY_ENCODER_HARDWARE_TESTS
export UI_SELECTOR=VoidDisplayUITests EXPECTED_XCODE_VERSION_PREFIX=27.2 EXPECTED_SWIFT_VERSION_PREFIX=6.4
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1
xcode_ready=true
select_required_xcode || xcode_ready=false
mkdir -p "$root/runs"
root="$(cd "$root" && pwd -P)"
[[ "$root" == "$ROOT_DIR"/.ai-tmp/* ]] || die "Candidate artifacts must stay in .ai-tmp."
out="$(mktemp -d "$root/runs/run.XXXXXX")"
report="$TOOL_ROOT/scripts/lib/candidate_report.mjs"
node "$report" plan "$out" "$root" "$destination" "$base" "$media_reference" "$focus"
if [[ "$plan_only" == true ]]; then exit 0; fi
exec 7>>"$root/.candidate.lock"
/usr/bin/lockf -s -t 0 7 || die "Another acceptance run owns this output."
input="$(jq -er .fingerprint "$out/plan.json")"
active=""
stage=initialization
started=$SECONDS
record() {
	jq -cn --arg name "$1" --arg status "$2" --arg reason "$3" --argjson seconds "$4" \
		'{name:$name,status:$status,reason:$reason,seconds:$seconds}' >>"$out/checks.jsonl"
	info "$1 · $2 · $3"
}
finish() {
	local rc=$?
	trap - EXIT INT TERM HUP
	set +e
	if [[ -n "$active" ]]; then
		kill -TERM "$active" 2>/dev/null
		wait "$active" 2>/dev/null
	fi
	ui_session_release
	if [[ "$rc" != 0 ]]; then record "$stage" interrupted "exit_$rc" "$((SECONDS - started))"; fi
	node "$report" report "$out" "$root" || rc=1
	exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
unchanged() {
	require_source_tree_unchanged "$input" "candidate $stage"
}
has_risk() { jq -e --arg name "$1" '.risks[$name] != null' "$out/plan.json" >/dev/null; }
run() {
	stage="$1"
	shift
	unchanged
	started=$SECONDS
	local rc=0 status=failed reason detail
	case "$stage" in
	single | dual | sharing | media | native)
		verify_signed_runtime "$signed_root" "$input" "$pinned" >>"$out/signature.log" 2>&1 || die "Candidate verification failed."
		if ! node "$report" can-enter "$out" >>"$out/safety.log" 2>&1; then
			record "$stage" blocked protection_unverified 0
			exit 0
		fi
		;;
	esac
	info "Candidate $stage · $out/$stage.log"
	"$@" >"$out/$stage.log" 2>&1 &
	active=$!
	wait "$active" || rc=$?
	active=""
	case "$rc" in 129 | 130 | 143) exit "$rc" ;; esac
	unchanged
	if [[ "$rc" == 0 ]]; then
		record "$stage" passed passed "$((SECONDS - started))"
		stage=preparation
		return 0
	fi
	reason="exit_$rc"
	case "$stage" in
	launch | single | dual | sharing | media)
		if [[ -f "$out/$stage.json" ]]; then
			detail="$(jq -er '.reason|select(test("^[A-Za-z0-9_-]+$"))' "$out/$stage.json" 2>/dev/null || true)"
			reason="${detail:-missing_observations}"
			if jq -e '.status=="blocked" and (.entered==false or (.cleanup|.resources_released and .configuration_unchanged and .primary_unchanged and .count_unchanged))' "$out/$stage.json" >/dev/null; then
				status=blocked
			elif jq -e '.status=="unknown"' "$out/$stage.json" >/dev/null; then status=unknown; fi
		fi
		;;
	native | coverage | safety_tests)
		if [[ "$rc" == 75 ]]; then
			status=blocked
			reason=resource_busy
		elif [[ "$stage" == native && "$rc" == 78 ]]; then
			status=blocked
			reason=desktop_topology_unavailable
		fi
		;;
	signed)
		if jq -e '.reason=="signing_preflight_failed"' "$signed_root/xcode-build/xcode-summary.json" >/dev/null 2>&1; then
			status=blocked
			reason=missing_signing_identity
		fi
		;;
	regression)
		if [[ "$rc" == 75 ]] || jq -e '.phase=="resource_busy"' "$root/regression/full-regression-summary.json" >/dev/null 2>&1; then
			status=blocked
			reason=regression_busy
			regression_busy=true
		elif jq -e '.phase=="ui"' "$root/regression/full-regression-summary.json" >/dev/null 2>&1 &&
			jq -e '.reason | IN("ui_session_acquire_failed","environment_automation_failure")' \
				"$root/regression/xcode-test/ui-smoke-summary.json" >/dev/null 2>&1; then
			status=blocked
			reason=ui_setup
		fi
		;;
	esac
	record "$stage" "$status" "$reason" "$((SECONDS - started))"
	stage=preparation
	return 1
}
regression_busy=false
ready=true
if [[ "$xcode_ready" != true ]]; then
	record toolchain blocked xcode_or_swift_unavailable 0
	if [[ -z "$focus" ]] && has_risk release; then run release "$TOOL_ROOT/scripts/ci/test_release_evidence.sh" || :; fi
	exit 0
fi
run_automation() {
	run format "$TOOL_ROOT/scripts/ci/test_unit_filters.sh" --qualify-results || ready=false
	if jq -e '.tools.go' "$out/plan.json" >/dev/null; then
		if has_risk media; then export VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1; fi
		run regression "$TOOL_ROOT/scripts/ci/full_regression.sh" --destination "$destination" --out-dir "$root/regression" || :
		if [[ "$regression_busy" == false ]] && grep -qx unit "$root/regression/completed" 2>/dev/null; then
			run coverage "$TOOL_ROOT/scripts/ci/coverage.sh" --from-unit "$root/regression/unit" --out-dir "$out/coverage" || :
		else
			record coverage not_run missing_unit_evidence 0
		fi
		if has_risk release; then
			# The static gate already ran the release fixtures before UI and postflight.
			if [[ "$regression_busy" == false ]] && grep -qx static "$root/regression/completed" 2>/dev/null &&
				jq -e '.status=="passed" and .cases==["publish","recovery","missing_architecture","asset_preflight"]' "$root/regression/static-workspace/release-fixtures.json" >/dev/null; then
				record release passed verified_in_static 0
			else
				record release incomplete missing_static_evidence 0
			fi
		fi
	else
		record regression blocked go_unavailable 0
		record coverage not_run missing_unit_evidence 0
		if has_risk release; then run release "$TOOL_ROOT/scripts/ci/test_release_evidence.sh" || :; fi
		ready=false
	fi
	if node "$report" automation "$out" "$root" >"$out/automation.log" 2>&1; then
		jq -se 'any(.[]; .name=="regression" and .status=="passed")' "$out/checks.jsonl" >/dev/null || ready=false
	else
		if [[ "$?" != 2 ]] || ! jq -se 'any(.[]; .name=="regression" and .status=="blocked")' "$out/checks.jsonl" >/dev/null; then ready=false; fi
		record reconciliation incomplete missing_automated_evidence 0
	fi
	if has_risk media; then
		run encoder "$TOOL_ROOT/scripts/dev/display_quality_benchmark.sh" --size 1080p --fps 60 --seconds 10 --rounds 1 --output "$out/encoder" || :
	fi
}
if [[ -z "$focus" ]]; then
	run_automation
else
	stage=safety
	started=$SECONDS
	safety_rc=0
	node "$report" safety "$out" >"$out/safety.log" 2>&1 || safety_rc=$?
	if [[ "$safety_rc" == 2 ]]; then
		filter="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --desktop-filter)"
		[[ -n "$filter" ]] || die "Missing desktop safety selectors."
		run safety_tests "$TOOL_ROOT/scripts/ci/unit.sh" --filter "$filter" --out-dir "$out/safety-unit" || exit 0
		stage=safety
		safety_rc=0
		node "$report" safety "$out" >>"$out/safety.log" 2>&1 || safety_rc=$?
	fi
	if [[ "$safety_rc" != 0 ]]; then
		record safety blocked protection_unverified "$((SECONDS - started))"
		exit 0
	fi
	record safety passed verified "$((SECONDS - started))"
fi
run desktop_build swift build --product DesktopAcceptance || ready=false
if [[ -s "$out/desktop_build.log" ]]; then scan_build_log_for_diagnostics DesktopAcceptance "$out/desktop_build.log"; fi
signed_root="$AI_TMP_DIR/signed-runtime/current"
if [[ "$media_reference" == measured:* ]]; then
	[[ "$focus" == media ]] || die "A measured workspace is only valid for supplemental media comparison."
	signed_root="$AI_TMP_DIR/signed-runtime/comparison"
fi
acquire_output() {
	stage="$1"
	started=$SECONDS
	local rc=0
	signed_output_enter "$2" || rc=$?
	if [[ "$rc" != 0 ]]; then
		if [[ "$rc" == 75 ]]; then
			record "$stage" blocked resource_busy "$((SECONDS - started))"
		else
			record "$stage" failed output_unavailable "$((SECONDS - started))"
		fi
		return 1
	fi
}
acquire_output signed_output "$signed_root" || exit 0
summary="$signed_root/signed-runtime-summary.json"
if run signed "$TOOL_ROOT/scripts/dev/build_signed_runtime.sh" --out-dir "$signed_root" --destination "$destination"; then
	pinned="$(shasum -a 256 <"$summary" | awk '{print $1}')"
	verify_signed_runtime "$signed_root" "$input" "$pinned" >"$out/signature.log" 2>&1
	jq '{status,bundle_identifier,team_identifier,destination,source_fingerprint,app_sha256,host_sha256,
        signing_authority:(if .signing_authority|startswith("Apple Development: ") then "Apple Development: verified" else null end)}' \
		"$summary" >"$out/signed.json"
else
	ready=false
fi
if [[ "$ready" != true ]]; then
	record desktop not_run prerequisites_incomplete 0
	exit 0
fi
bin="$(swift build --show-bin-path)/DesktopAcceptance"
media_args=()
prepare_reference() {
	local baseline expected actual
	baseline="$AI_TMP_DIR/signed-runtime/baselines/$(jq -er .mediaReference.revision "$out/plan.json")"
	if [[ "$media_reference" == measured:* ]]; then baseline="$AI_TMP_DIR/signed-runtime/current"; fi
	acquire_output baseline_output "$baseline" || return 1
	expected="$(jq -er .mediaReference.summary "$out/plan.json")"
	if ! actual="$(shasum -a 256 <"$baseline/signed-runtime-summary.json" | awk '{print $1}')" || [[ "$actual" != "$expected" ]]; then
		record baseline_output failed media_reference_changed "$((SECONDS - started))"
		return 1
	fi
	if ! (verify_signed_runtime "$baseline" "$(jq -r .mediaReference.source "$out/plan.json")" "$expected") >>"$out/signature.log" 2>&1; then
		record baseline_output failed invalid_signature "$((SECONDS - started))"
		return 1
	fi
	record baseline_output passed passed "$((SECONDS - started))"
	stage=preparation
	media_args=(--baseline "$baseline/signed-runtime-summary.json")
}
if ! ui_session_enter 0; then
	record desktop blocked session_busy 0
	exit 0
fi
for name in single dual sharing media; do
	if [[ -n "$focus" && "$focus" != desktop && "$name" != "$focus" ]]; then continue; fi
	if [[ "$name" == media ]]; then
		has_risk media || continue
		if jq -e '.mediaReference.available' "$out/plan.json" >/dev/null && ! prepare_reference; then
			record media not_run reference_unavailable 0
			stage=preparation
			continue
		fi
	fi
	args=("$bin" --summary "$summary" --output "$out/$name.json" --stage "$name")
	if [[ "$name" == media && "${#media_args[@]}" != 0 ]]; then args+=("${media_args[@]}"); fi
	rc=0
	run "$name" "${args[@]}" || rc=1
	if [[ "$name" == media && "$rc" == 0 ]]; then
		run media_readback "$bin" --verify-media "$out/media.json" || rc=1
	fi
	if ! node "$report" can-continue "$out" "$name"; then
		exit 0
	fi
	if [[ "$rc" != 0 ]]; then
		if [[ "$name" == sharing || "$name" == media ]]; then
			if [[ "$name" == sharing ]] && has_risk media; then
				if ! jq -e '.mediaReference.available' "$out/plan.json" >/dev/null; then
					record media blocked missing_media_baseline 0
				else record media not_run playback_incomplete 0; fi
			fi
			break
		fi
		exit 0
	fi
done
if has_risk display; then
	run native "$TOOL_ROOT/scripts/dev/verify_display_host.sh" "$summary" "$out/native" || :
fi
unchanged
