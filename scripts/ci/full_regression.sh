#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/architecture.sh
source "$TOOL_ROOT/scripts/lib/architecture.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/parallel.sh
source "$TOOL_ROOT/scripts/lib/parallel.sh"
# shellcheck source=scripts/lib/checkpoint.sh
source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
# shellcheck source=scripts/lib/xcresult.sh
source "$TOOL_ROOT/scripts/lib/xcresult.sh"
# shellcheck source=scripts/lib/release_binaries.sh
source "$TOOL_ROOT/scripts/lib/release_binaries.sh"

cd "$ROOT_DIR"

OUT_DIR="${OUT_DIR:-$(make_artifact_dir full-regression)}"
DESTINATION="${DESTINATION:-$(xcode_destination_for_arch arm64)}"
UI_SELECTOR="${UI_SELECTOR:-VoidDisplayUITests}"
RUN_UI_TESTS="true"
RUN_RELEASE_SMOKE="true"
RUN_XCODE_PREFLIGHT="true"
RESTART="false"

while [[ $# -gt 0 ]]; do
	case "$1" in
	--out-dir)
		OUT_DIR="$(normalize_path "$2")"
		shift 2
		;;
	--destination)
		DESTINATION="$2"
		shift 2
		;;
	--ui-selector)
		UI_SELECTOR="$2"
		shift 2
		;;
	--skip-ui-tests)
		RUN_UI_TESTS="false"
		shift
		;;
	--skip-release-smoke)
		RUN_RELEASE_SMOKE="false"
		shift
		;;
	--skip-xcode-preflight)
		RUN_XCODE_PREFLIGHT="false"
		shift
		;;
	--restart)
		RESTART="true"
		shift
		;;
	*)
		die "Unknown argument: $1"
		;;
	esac
done

require_repository_tool_root "Full regression resume"
mkdir -p "$OUT_DIR"
exec 8>>"$OUT_DIR/.full-regression.lock"
if ! /usr/bin/lockf -s -t 0 8; then
	warn "Another full regression run is already using OUT_DIR: $OUT_DIR"
	exit 75
fi
regression_started_at="$(date +%s)"
summary_path="$OUT_DIR/full-regression-summary.json"
summary_terminal="false"
failure_phase="initialization"
rm -f -- "$summary_path"
# Only stages selected by this invocation may contribute independent evidence.
: >"$OUT_DIR/completed"

cleanup_full_regression() {
	local exit_status=$?
	local elapsed_seconds

	trap - EXIT INT TERM
	parallel_group_cancel
	if [[ "$exit_status" -ne 0 && "$summary_terminal" != "true" ]] && command -v jq >/dev/null 2>&1; then
		set +e
		elapsed_seconds="$(($(date +%s) - regression_started_at))"
		write_json_file "$summary_path" \
			--arg status "failed" \
			--arg phase "$failure_phase" \
			--arg destination "$DESTINATION" \
			--arg ui_selector "$UI_SELECTOR" \
			--argjson elapsed_seconds "$elapsed_seconds" \
			'{status: $status, phase: $phase, destination: $destination, ui_selector: $ui_selector, elapsed_seconds: $elapsed_seconds}'
	fi
	exit "$exit_status"
}
trap cleanup_full_regression EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failure_phase="build_input_rejected"
require_xcode_build_environment
failure_phase="initialization"

require_command codesign git go jq lipo node rg shasum swift sw_vers xcodebuild xcrun
select_required_xcode
shared_derived_data="$OUT_DIR/xcode-shared/DerivedData"
checkpoint_path="$OUT_DIR/full-regression-checkpoint.json"
xcode_preflight_action="build-for-testing"
if [[ "$RUN_XCODE_PREFLIGHT" != "true" ]]; then
	xcode_preflight_action="skipped"
elif [[ "$RUN_UI_TESTS" != "true" ]]; then
	xcode_preflight_action="build"
fi
if [[ "$RUN_UI_TESTS" == "true" && "$RUN_XCODE_PREFLIGHT" != "true" ]]; then
	die "--skip-xcode-preflight requires --skip-ui-tests because UI tests need build-for-testing products."
fi

if [[ "$RESTART" == "true" ]]; then
	rm -f "$checkpoint_path"
fi

fingerprints="$(source_tree_fingerprint all unit xcode release)"
read -r source_fingerprint unit_source xcode_source release_source <<<"$fingerprints"
xcode_identity="$SELECTED_XCODE_IDENTITY"
swift_identity="$SELECTED_SWIFT_IDENTITY"
go_identity="$(go version)"
node_identity="$(node --version)"
platform_identity="macOS $(sw_vers -productVersion) $(sw_vers -buildVersion) $(uname -m)"
common_input="$(checkpoint_run_fingerprint "$xcode_identity" "$swift_identity" \
	"$go_identity" "$node_identity" "$platform_identity")"
xcode_input="$(checkpoint_run_fingerprint "$xcode_source" "$xcode_identity" "$platform_identity" "$DESTINATION")"
ui_fingerprint="$(checkpoint_run_fingerprint ui "$xcode_input" "$UI_SELECTOR")"
resumed_stages=()

write_json_file "$summary_path" \
	--arg status "running" \
	--arg phase "$failure_phase" \
	--arg destination "$DESTINATION" \
	--arg ui_selector "$UI_SELECTOR" \
	'{status: $status, phase: $phase, destination: $destination, ui_selector: $ui_selector}'

summary_passed_for_action() {
	local summary_path="$1"
	local expected_action="$2"
	local expected_destination="$3"

	[[ -f "$summary_path" ]] &&
		jq -e \
			--arg action "$expected_action" \
			--arg destination "$expected_destination" \
			'.status == "passed" and .action == $action and .destination == $destination' \
			"$summary_path" >/dev/null 2>&1
}

summary_referenced_file_exists() {
	local summary_path="$1"
	local key="$2"
	local referenced_path

	referenced_path="$(jq -er --arg key "$key" '.[$key] | select(type == "string" and length > 0)' "$summary_path")" || return 1
	[[ -f "$referenced_path" ]]
}

static_evidence_valid() {
	[[ -f "$OUT_DIR/lanes/static.log" ]] || return 1
	rg -q 'Static gate passed\.' "$OUT_DIR/lanes/static.log"
}

unit_evidence_valid() {
	local unit_summary="$OUT_DIR/unit/unit-summary.json"
	local key scope
	scope="$(jq -er '.scope_key|select(length>0)' "$unit_summary")" || return 1
	key="$(jq -er '.case_key|select(length>0)' "$unit_summary")" || return 1
	if checkpoint_unit_unresolved "$key" "$OUT_DIR/unit/test-results.json" "$scope"; then return 1; fi

	jq -e '.status == "passed" and .swift_test_count > 0 and .javascript_test_count > 0 and .go_package_count > 0 and .go_race == true' \
		"$unit_summary" >/dev/null 2>&1 || return 1
	jq -e '.mode=="full" and .coverage == "YES" and .errors == [] and (.cases|length)>0' "$OUT_DIR/unit/test-results.json" >/dev/null 2>&1 || return 1
	summary_referenced_file_exists "$unit_summary" swift_log || return 1
	summary_referenced_file_exists "$unit_summary" javascript_log || return 1
	summary_referenced_file_exists "$unit_summary" go_log
}

xcode_preflight_evidence_valid() {
	local xcode_summary="$OUT_DIR/xcode-build/xcode-summary.json"
	local ui_summary="$OUT_DIR/xcode-build/ui-smoke-summary.json"
	local products

	if [[ "$RUN_UI_TESTS" == "true" ]]; then
		jq -e '.status == "passed" and .build_only == true' "$ui_summary" >/dev/null 2>&1 || return 1
		products="$(jq -er '.derived_data_path' "$ui_summary")" || return 1
		xcode_test_products_exist "$products" Debug "$DESTINATION" \
			"$(source_tree_fingerprint xcode)" "$xcode_identity" "$ROOT_DIR" VoidDisplay.xcodeproj VoidDisplay || return 1
		if [[ "$(jq -r '.test_evidence_reused' "$ui_summary")" == "true" ]]; then
			xcresult_test_evidence_valid "$(jq -r '.result_bundle' "$ui_summary")" "$UI_SELECTOR"
		fi
	else
		summary_passed_for_action "$xcode_summary" "$xcode_preflight_action" "$DESTINATION" || return 1
		summary_referenced_file_exists "$xcode_summary" log_path || return 1
		[[ -d "$shared_derived_data/Build/Products/Debug/VoidDisplay.app" ]]
	fi
}

ui_can_resume() {
	local result_bundle root key
	root="$(normalize_path "${UI_TEST_EVIDENCE_ROOT:-$ROOT_DIR/.ai-tmp/test-evidence/ui}")"
	key="$(checkpoint_ui_key "$(source_tree_fingerprint xcode)" "$xcode_identity" "$DESTINATION")"
	if checkpoint_ui_unresolved "$root/failures/$key" "$(jq -cn --arg selector "$UI_SELECTOR" '[$selector]')"; then return 1; fi

	local digest
	digest="$(ui_digest 2>/dev/null)" || return 1
	checkpoint_stage_passed "$checkpoint_path" ui "$digest" || return 1
	xcode_preflight_evidence_valid || return 1
	jq -e --arg selector "$UI_SELECTOR" \
		'.status == "passed" and .build_only == false and .only_testing == [$selector]' \
		"$OUT_DIR/xcode-test/ui-smoke-summary.json" >/dev/null 2>&1 || return 1
	result_bundle="$(jq -er '.result_bundle | select(type == "string" and length > 0)' "$OUT_DIR/xcode-test/ui-smoke-summary.json")" || return 1
	xcresult_test_evidence_valid "$result_bundle" "$UI_SELECTOR"
}

release_smoke_evidence_valid() {
	local release_summary="$OUT_DIR/release-smoke-arm64/release-smoke-summary.json"
	local app_path
	local release_log

	jq -e '.status == "passed" and .arch == "arm64" and .label == "arm64"' \
		"$release_summary" >/dev/null 2>&1 || return 1
	app_path="$(jq -er '.app_path | select(type == "string" and length > 0)' "$release_summary")" || return 1
	release_log="$(jq -er '.log_path | select(type == "string" and length > 0)' "$release_summary")" || return 1
	[[ -f "$release_log" ]] || return 1
	(
		validate_release_app_binaries "$app_path" arm64
		codesign --verify --deep --strict "$app_path"
	) >/dev/null 2>&1
}

ui_digest() {
	local summary="$OUT_DIR/xcode-test/ui-smoke-summary.json" products bundle
	products="$(jq -er .derived_data_path "$summary")" || return 1
	bundle="$(xcresult_digest "$(jq -er .result_bundle "$summary")")" || return 1
	checkpoint_evidence_digest "$ui_fingerprint/$bundle" "$summary" "$OUT_DIR/xcode-test/ui-test-report.json" "$(xcode_test_products_manifest_path "$products")"
}

# Each checkpoint binds just the inputs and artifacts of its own gate.
gate_digest() {
	local gate="$1" key="$2" summary raw products app files=()
	case "$gate" in
	static) files=("$OUT_DIR/lanes/static.log" "$OUT_DIR/static-workspace/release-fixtures.json") ;;
	unit)
		summary="$OUT_DIR/unit/unit-summary.json"
		raw="$(jq -er .raw "$summary")" || return 1
		files=("$summary" "$OUT_DIR/unit-receipt.json" "$OUT_DIR/unit/test-results.json" "$OUT_DIR/unit/coverage.json" "$raw"/tests*.xml "$raw/discovered.txt"
			"$(jq -er .swift_log "$summary")" "$(jq -er .javascript_log "$summary")" "$(jq -er .go_log "$summary")")
		;;
	xcode-preflight)
		if [[ "$RUN_UI_TESTS" == true ]]; then
			summary="$OUT_DIR/xcode-build/ui-smoke-summary.json"
			products="$(jq -er .derived_data_path "$summary")" || return 1
			files=("$summary" "$(xcode_test_products_manifest_path "$products")")
		else
			summary="$OUT_DIR/xcode-build/xcode-summary.json"
			app="$shared_derived_data/Build/Products/Debug/VoidDisplay.app"
			files=("$summary" "$(jq -er .log_path "$summary")" "$app/Contents/Info.plist" "$app/Contents/MacOS/"*)
		fi
		;;
	release-smoke-arm64)
		summary="$OUT_DIR/release-smoke-arm64/release-smoke-summary.json"
		app="$(jq -er .app_path "$summary")" || return 1
		files=("$summary" "$(jq -er .log_path "$summary")" "$app/Contents/MacOS/VoidDisplay" "$app/Contents/MacOS/VoidDisplayHost")
		;;
	*) return 1 ;;
	esac
	checkpoint_evidence_digest "$key" "${files[@]}"
}

gate_valid() {
	case "$1" in
	static) static_evidence_valid ;;
	unit) unit_evidence_valid ;;
	xcode-preflight) xcode_preflight_evidence_valid ;;
	release-smoke-arm64) release_smoke_evidence_valid ;;
	*) return 1 ;;
	esac
}

begin_phase() {
	failure_phase="$1"
	phase_started=$SECONDS
	phase_reused=0
	phase_keys=()
}

schedule_gate() {
	local gate="$1" key digest prior
	key="$(checkpoint_run_fingerprint "$gate" "$2")"
	shift 2
	if [[ -s "$checkpoint_path" ]] && ! checkpoint_has_failure "$key" &&
		digest="$(gate_digest "$gate" "$key" 2>/dev/null)" &&
		checkpoint_stage_passed "$checkpoint_path" "$gate" "$digest" && gate_valid "$gate"; then
		prior="$(checkpoint_stage_duration "$checkpoint_path" "$gate")"
		if ((prior > phase_reused)); then phase_reused=$prior; fi
		resumed_stages+=("$gate")
		printf '%s\n' "$gate" >>"$OUT_DIR/completed"
		info "Reusing verified $gate results."
		return
	fi
	checkpoint_invalidate_stage "$checkpoint_path" "$gate"
	if [[ ${#phase_keys[@]} == 0 ]]; then parallel_group_begin; fi
	phase_keys+=("$key")
	parallel_group_start "$gate" "$OUT_DIR/lanes/$gate.log" env ROOT_DIR="$ROOT_DIR" TOOL_ROOT="$TOOL_ROOT" "$@"
}

finish_phase() {
	local gate key index digest code=0
	phase_duration=0
	if [[ ${#phase_keys[@]} == 0 ]]; then return; fi
	parallel_group_wait "full regression $failure_phase" || code=$?
	case "$code" in 129 | 130 | 143) exit "$code" ;; esac
	require_source_tree_unchanged "$source_fingerprint" "full regression $failure_phase"
	phase_duration=$((SECONDS - phase_started))
	for index in "${!phase_keys[@]}"; do
		gate="${PARALLEL_JOB_NAMES[$index]}"
		key="${phase_keys[$index]}"
		if [[ "${PARALLEL_JOB_STATUSES[$index]}" != 0 ]]; then
			if [[ "${PARALLEL_JOB_STATUSES[$index]}" != 75 ]]; then
				checkpoint_record_failure "$key" "$failure_phase $gate $OUT_DIR"
			fi
			if [[ "${PARALLEL_JOB_STATUSES[$index]}" == 75 ]]; then
				blocked_phase="${blocked_phase:-resource_busy}"
			else
				blocked_phase="$failure_phase"
			fi
		elif checkpoint_has_failure "$key"; then
			blocked_phase="${blocked_phase:-$failure_phase}"
		else
			digest="$(gate_digest "$gate" "$key")"
			printf '%s\n' "$gate" >>"$OUT_DIR/completed"
			checkpoint_mark_stage_passed "$checkpoint_path" "$gate" "$digest" "$source_fingerprint" "$(<"$OUT_DIR/lanes/$gate.log.seconds")"
		fi
	done
}

blocked_phase=""
begin_phase preflight
schedule_gate static "$common_input/$source_fingerprint" AI_TMP_DIR="$OUT_DIR/static-workspace" "$TOOL_ROOT/scripts/ci/static.sh" --contracts
schedule_gate unit "$common_input/$unit_source/${VOIDDISPLAY_ENCODER_HARDWARE_TESTS:-0}" \
	"$TOOL_ROOT/scripts/ci/unit.sh" --go-race --enable-code-coverage YES --out-dir "$OUT_DIR/unit" --receipt "$OUT_DIR/unit-receipt.json"
if [[ "$RUN_XCODE_PREFLIGHT" == true ]]; then
	xcode_preflight=("$TOOL_ROOT/scripts/ci/xcode.sh" --action build --configuration Debug --derived-data-path "$shared_derived_data")
	if [[ "$RUN_UI_TESTS" == true ]]; then
		xcode_preflight=("$TOOL_ROOT/scripts/ci/ui_smoke.sh" --build-only --only-testing "$UI_SELECTOR")
	fi
	schedule_gate xcode-preflight "$xcode_input/$xcode_preflight_action" "${xcode_preflight[@]}" --destination "$DESTINATION" --out-dir "$OUT_DIR/xcode-build"
fi
finish_phase
preflight_duration_seconds=$phase_duration
preflight_reused_duration_seconds=$phase_reused

ui_duration_seconds=0
ui_reused_duration_seconds=0
if [[ "$RUN_UI_TESTS" == true && -z "$blocked_phase" ]]; then
	failure_phase="ui"
	require_source_tree_unchanged "$source_fingerprint" "the transition to full regression UI tests"
	if ui_can_resume; then
		ui_reused_duration_seconds="$(checkpoint_stage_duration "$checkpoint_path" ui)"
		resumed_stages+=(ui)
		info "Reusing completed full regression stage: ui"
	else
		checkpoint_invalidate_stage "$checkpoint_path" ui
		ui_started_at="$(date +%s)"
		ui_command=("$TOOL_ROOT/scripts/ci/ui_smoke.sh")
		if [[ "$RESTART" == "true" ]]; then ui_command+=(--rerun); fi
		parallel_group_begin
		parallel_group_start_streamed ui "$OUT_DIR/lanes/ui.log" \
			env ROOT_DIR="$ROOT_DIR" TOOL_ROOT="$TOOL_ROOT" "${ui_command[@]}" \
			--destination "$DESTINATION" \
			--only-testing "$UI_SELECTOR" \
			--out-dir "$OUT_DIR/xcode-test"
		parallel_group_wait "full regression UI" || {
			code=$?
			if [[ $code == 130 || $code == 143 ]]; then exit "$code"; fi
			if [[ "$code" == 75 ]]; then blocked_phase=resource_busy; else blocked_phase=ui; fi
		}
		ui_duration_seconds="$(($(date +%s) - ui_started_at))"
		require_source_tree_unchanged "$source_fingerprint" "full regression UI tests"
		if [[ -z "$blocked_phase" ]]; then
			digest="$(ui_digest)"
			checkpoint_mark_stage_passed "$checkpoint_path" ui "$digest" "$source_fingerprint" "$ui_duration_seconds"
		fi
	fi
	if [[ -z "$blocked_phase" ]]; then printf '%s\n' ui >>"$OUT_DIR/completed"; fi
fi

require_source_tree_unchanged "$source_fingerprint" "the transition to full regression postflight"
begin_phase postflight
if [[ "$RUN_RELEASE_SMOKE" == true ]]; then
	schedule_gate release-smoke-arm64 "$common_input/$release_source/arm64" "$TOOL_ROOT/scripts/ci/release_smoke.sh" \
		--arch arm64 --label arm64 --out-dir "$OUT_DIR/release-smoke-arm64"
fi
finish_phase
postflight_duration_seconds=$phase_duration
postflight_reused_duration_seconds=$phase_reused
if [[ -n "$blocked_phase" ]]; then
	failure_phase="$blocked_phase"
	die "Independent checks completed. Required $blocked_phase checks did not pass."
fi
failure_phase="summary"
require_source_tree_unchanged "$source_fingerprint" "full regression summary generation"
total_duration_seconds="$(($(date +%s) - regression_started_at))"
resumed_stages_json='[]'
if [[ "${#resumed_stages[@]}" -gt 0 ]]; then
	resumed_stages_json="$(printf '%s\n' "${resumed_stages[@]}" | jq -R . | jq -s .)"
fi

write_json_file "$summary_path" \
	--slurpfile unit "$OUT_DIR/unit-receipt.json" \
	--arg status "passed" \
	--arg destination "$DESTINATION" \
	--arg ui_selector "$UI_SELECTOR" \
	--arg out_dir "$OUT_DIR" \
	--arg checkpoint_path "$checkpoint_path" \
	--argjson ui_tests_enabled "$([[ "$RUN_UI_TESTS" == "true" ]] && printf true || printf false)" \
	--argjson release_smoke_enabled "$([[ "$RUN_RELEASE_SMOKE" == "true" ]] && printf true || printf false)" \
	--argjson xcode_preflight_enabled "$([[ "$RUN_XCODE_PREFLIGHT" == "true" ]] && printf true || printf false)" \
	--argjson resumed_stages "$resumed_stages_json" \
	--argjson preflight_duration_seconds "$preflight_duration_seconds" \
	--argjson ui_duration_seconds "$ui_duration_seconds" \
	--argjson postflight_duration_seconds "$postflight_duration_seconds" \
	--argjson preflight_reused_duration_seconds "$preflight_reused_duration_seconds" \
	--argjson ui_reused_duration_seconds "$ui_reused_duration_seconds" \
	--argjson postflight_reused_duration_seconds "$postflight_reused_duration_seconds" \
	--argjson total_duration_seconds "$total_duration_seconds" \
	--arg source_fingerprint "$source_fingerprint" \
	'{unit:$unit[0],status: $status, source_fingerprint:$source_fingerprint, destination: $destination, ui_selector: $ui_selector, out_dir: $out_dir, checkpoint_path: $checkpoint_path, ui_tests_enabled: $ui_tests_enabled, release_smoke_enabled: $release_smoke_enabled, xcode_preflight_enabled: $xcode_preflight_enabled, resumed_stages: $resumed_stages, execution: {preflight_duration_seconds: $preflight_duration_seconds, ui_duration_seconds: $ui_duration_seconds, postflight_duration_seconds: $postflight_duration_seconds, total_duration_seconds: $total_duration_seconds}, reused_evidence: {preflight_duration_seconds: $preflight_reused_duration_seconds, ui_duration_seconds: $ui_reused_duration_seconds, postflight_duration_seconds: $postflight_reused_duration_seconds}}'
summary_terminal="true"

info "Full regression gate passed."
info "Summary: $summary_path"
