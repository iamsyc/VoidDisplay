#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/ui_test_session.sh
source "$TOOL_ROOT/scripts/lib/ui_test_session.sh"
# shellcheck source=scripts/lib/checkpoint.sh
source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"
# shellcheck source=scripts/lib/architecture.sh
source "$TOOL_ROOT/scripts/lib/architecture.sh"
# shellcheck source=scripts/lib/xcresult.sh
source "$TOOL_ROOT/scripts/lib/xcresult.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/release_binaries.sh
source "$TOOL_ROOT/scripts/lib/release_binaries.sh"
# shellcheck source=scripts/lib/parallel.sh
source "$TOOL_ROOT/scripts/lib/parallel.sh"

cd "$ROOT_DIR"

ACTION="build"
CONFIGURATION="Debug"
PROJECT_PATH="VoidDisplay.xcodeproj"
SCHEME="VoidDisplay"
DESTINATION="$(xcode_destination_for_arch arm64)"
OUT_DIR=""
DERIVED_DATA_PATH=""
RESULT_BUNDLE_PATH=""
RESULT_BUNDLE_PATH_EXPLICIT="false"
ONLY_TESTING=()
ONLY_TESTING_JSON='[]'
TEST_PLAN=""
SUMMARY_PATH=""
LOG_PATH=""
SIGNING_MODE="disabled"
DEVELOPMENT_IDENTIFIER=""
DEVELOPMENT_TEAM_IDENTIFIER=""
SUMMARY_TERMINAL="false"
SUMMARY_FAILURE_REASON="argument_validation_failed"
XCODEBUILD_PID=""
XCODEBUILD_STARTED="false"
XCODEBUILD_TEE_PID=""
XCODEBUILD_LOG_FIFO=""
cache_session=""

release_ui_test_session() {
	ui_session_release
}

write_failed_summary_on_exit() {
	local exit_status=$?
	local failure_summary_path="${SUMMARY_PATH:-$OUT_DIR/xcode-summary.json}"
	trap - EXIT
	if [[ -n "$XCODEBUILD_LOG_FIFO" ]]; then
		rm -f -- "$XCODEBUILD_LOG_FIFO"
	fi
	release_ui_test_session || true
	if [[ -n "$cache_session" ]]; then
		rm -rf -- "$cache_session"
	fi
	if [[ "$exit_status" -ne 0 && "$SUMMARY_TERMINAL" != "true" ]]; then
		set +e
		local current_log="" current_result=""
		if [[ "$XCODEBUILD_STARTED" == "true" ]]; then
			current_log="$LOG_PATH"
			if [[ "$is_test_action" == "true" ]]; then current_result="$RESULT_BUNDLE_PATH"; fi
		fi
		rm -f -- "$failure_summary_path"
		if command -v jq >/dev/null 2>&1; then
			write_json_file "$failure_summary_path" \
				--arg status "failed" \
				--arg reason "$SUMMARY_FAILURE_REASON" \
				--arg action "$ACTION" \
				--arg configuration "$CONFIGURATION" \
				--arg destination "$DESTINATION" \
				--arg signing_mode "$SIGNING_MODE" \
				--arg log_path "$current_log" \
				--arg result_bundle "$current_result" \
				--arg test_plan "$TEST_PLAN" \
				--argjson only_testing "$ONLY_TESTING_JSON" \
				'{status: $status, reason: $reason, action: $action, configuration: $configuration, destination: $destination, signing_mode: $signing_mode, log_path: $log_path, result_bundle: $result_bundle, test_plan: $test_plan, only_testing: $only_testing}'
		fi
	fi
	exit "$exit_status"
}

stop_xcodebuild_after_signal() {
	local signal_name="$1"

	[[ -n "$XCODEBUILD_PID" ]] || return 0
	parallel_stop_process_tree "$XCODEBUILD_PID" "$signal_name"
	XCODEBUILD_PID=""
}

finish_xcodebuild_log_stream() {
	local tee_status=0

	if [[ -n "$XCODEBUILD_TEE_PID" ]]; then
		wait "$XCODEBUILD_TEE_PID" || tee_status=$?
		XCODEBUILD_TEE_PID=""
	fi
	if [[ -n "$XCODEBUILD_LOG_FIFO" ]]; then
		rm -f -- "$XCODEBUILD_LOG_FIFO"
		XCODEBUILD_LOG_FIFO=""
	fi
	return "$tee_status"
}

forward_xcodebuild_signal() {
	local signal_name="$1"
	local exit_status="$2"

	trap '' INT TERM HUP
	stop_xcodebuild_after_signal "$signal_name"
	finish_xcodebuild_log_stream || true
	exit "$exit_status"
}
trap 'forward_xcodebuild_signal INT 130' INT
trap 'forward_xcodebuild_signal TERM 143' TERM
trap 'forward_xcodebuild_signal HUP 129' HUP

while [[ $# -gt 0 ]]; do
	case "$1" in
	--action)
		ACTION="$2"
		shift 2
		;;
	--configuration)
		CONFIGURATION="$2"
		shift 2
		;;
	--project)
		PROJECT_PATH="$2"
		shift 2
		;;
	--scheme)
		SCHEME="$2"
		shift 2
		;;
	--destination)
		DESTINATION="$2"
		shift 2
		;;
	--derived-data-path)
		DERIVED_DATA_PATH="$(normalize_path "$2")"
		shift 2
		;;
	--result-bundle-path)
		RESULT_BUNDLE_PATH="$(normalize_path "$2")"
		RESULT_BUNDLE_PATH_EXPLICIT="true"
		shift 2
		;;
	--only-testing)
		ONLY_TESTING+=("$2")
		shift 2
		;;
	--test-plan)
		TEST_PLAN="$2"
		shift 2
		;;
	--out-dir)
		OUT_DIR="$(normalize_path "$2")"
		shift 2
		;;
	--summary)
		SUMMARY_PATH="$(normalize_path "$2")"
		shift 2
		;;
	--signing)
		SIGNING_MODE="$2"
		shift 2
		;;
	--development-identifier)
		DEVELOPMENT_IDENTIFIER="$2"
		shift 2
		;;
	--development-team-identifier)
		DEVELOPMENT_TEAM_IDENTIFIER="$2"
		shift 2
		;;
	*)
		die "Unknown argument: $1"
		;;
	esac
done

local_cache="$(xcode_local_cache_path "$ACTION" "$CONFIGURATION" "$SIGNING_MODE" "$OUT_DIR" "$DERIVED_DATA_PATH")"
OUT_DIR="${OUT_DIR:-$(make_artifact_dir ci-xcode)}"
if [[ -n "$local_cache" ]]; then
	build_key="$(checkpoint_run_fingerprint "$PROJECT_PATH" "$SCHEME" "$DESTINATION")"
	build_root="$ROOT_DIR/.ai-tmp/xcode-local/$build_key"
	mkdir -p "$build_root"
	# Hold the lock through product verification. A second build in this same
	# worktree can still use the shared CAS with its own invocation directory.
	exec 7>>"$build_root/build.lock"
	if /usr/bin/lockf -s -t 0 7; then
		DERIVED_DATA_PATH="$build_root/DerivedData"
	fi
fi

# Resolve links and trailing slashes before selecting an owner. Do not publish
# even a failure summary into a directory owned by another signed session.
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
if [[ "$SIGNING_MODE" == development ]]; then
	[[ -z "$DERIVED_DATA_PATH" && -z "$SUMMARY_PATH" && -z "$RESULT_BUNDLE_PATH" ]] ||
		die "Signed builds require a dedicated output directory."
	if [[ "$OUT_DIR" == */xcode-build ]]; then signed_output_enter "${OUT_DIR%/xcode-build}"; else signed_output_enter "$OUT_DIR"; fi
	[[ ! -L "$OUT_DIR/DerivedData" ]] || die "Signed build data must be in the owned directory."
else
	env -u DEVELOPER_DIR /usr/bin/python3 - "$OUT_DIR" "${DERIVED_DATA_PATH:-$OUT_DIR/DerivedData}" "${RESULT_BUNDLE_PATH:-$OUT_DIR/XcodeTests.xcresult}" "$SUMMARY_PATH" <<'PY'
from pathlib import Path
import sys
for path in filter(None, sys.argv[1:]):
    real = Path(path).resolve()
    if any((parent / ".signed.lock").exists() for parent in (real, *real.parents)):
        sys.exit("Ordinary builds cannot write into a signed runtime output.")
PY
fi
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$OUT_DIR/DerivedData}"
RESULT_BUNDLE_PATH="${RESULT_BUNDLE_PATH:-$OUT_DIR/XcodeTests.xcresult}"
LOG_PATH="$OUT_DIR/xcode-$ACTION-$CONFIGURATION.log"
SUMMARY_PATH="${SUMMARY_PATH:-$OUT_DIR/xcode-summary.json}"
trap write_failed_summary_on_exit EXIT
rm -f -- "$SUMMARY_PATH"

SUMMARY_FAILURE_REASON="dependency_preflight_failed"
require_command jq
if [[ "${#ONLY_TESTING[@]}" -gt 0 ]]; then
	ONLY_TESTING_JSON="$(printf '%s\n' "${ONLY_TESTING[@]}" | jq -R . | jq -s .)"
fi

write_json_file "$SUMMARY_PATH" \
	--arg status "running" \
	--arg reason "in_progress" \
	--arg action "$ACTION" \
	--arg configuration "$CONFIGURATION" \
	--arg destination "$DESTINATION" \
	--arg signing_mode "$SIGNING_MODE" \
	'{status: $status, reason: $reason, action: $action, configuration: $configuration, destination: $destination, signing_mode: $signing_mode}'

SUMMARY_FAILURE_REASON="argument_validation_failed"
case "$ACTION" in
build | build-for-testing | test | test-without-building) ;;
*) die "Unsupported Xcode action: $ACTION" ;;
esac
if [[ "$ACTION" == "build-for-testing" || "$ACTION" == "test-without-building" ]]; then
	require_repository_tool_root "Xcode test product reuse"
fi

is_test_action="false"
case "$ACTION" in
test | test-without-building) is_test_action="true" ;;
esac

case "$SIGNING_MODE" in
disabled | development) ;;
*) die "Unsupported Xcode signing mode: $SIGNING_MODE" ;;
esac

if [[ "$is_test_action" == "true" && "${#ONLY_TESTING[@]}" -eq 0 && -z "$TEST_PLAN" ]]; then
	die "xcode.sh --action $ACTION requires --only-testing or --test-plan."
fi
SUMMARY_FAILURE_REASON="build_input_rejected"
require_xcode_build_environment
if [[ "$SIGNING_MODE" == "development" ]]; then
	[[ "$ACTION" == "build" ]] || die "Development signing is limited to build actions."
	[[ "$SCHEME" == "VoidDisplay" ]] || die "Development signing is limited to the VoidDisplay scheme."
	[[ "$CONFIGURATION" == "Debug" ]] || die "Development signing is limited to Debug builds."
	[[ "${GITHUB_ACTIONS:-false}" != true ]] || die "Acceptance is local only."
	[[ "$DEVELOPMENT_IDENTIFIER" == com.developerchen.voiddisplay.acceptance ]] ||
		die "Development signing requires --development-identifier."
	[[ -n "$DEVELOPMENT_TEAM_IDENTIFIER" ]] ||
		die "Development signing requires --development-team-identifier."
	validate_development_project_path \
		"$(normalize_path "$PROJECT_PATH")" \
		"$ROOT_DIR/VoidDisplay.xcodeproj"
	SUMMARY_FAILURE_REASON="signing_preflight_failed"
	require_command codesign security
	available_signing_identities="$(security find-identity -v -p codesigning)"
	rg -q '"Apple Development:' <<<"$available_signing_identities" ||
		die "No Apple Development signing identity is available."
fi

SUMMARY_FAILURE_REASON="dependency_preflight_failed"
require_command node rg xcodebuild xcrun awk tr tail

case "$ACTION" in
build | build-for-testing | test)
	require_command go
	go_mod_download_with_retry "$ROOT_DIR/Tools/VoidDisplayRelay"
	;;
esac

SUMMARY_FAILURE_REASON="toolchain_selection_failed"
select_required_xcode

if [[ "$ACTION" == "build-for-testing" || "$ACTION" == "test-without-building" ]]; then
	source_fingerprint="$(source_tree_fingerprint xcode)"
	xcode_identity="$SELECTED_XCODE_IDENTITY"
fi
if [[ "$ACTION" == "test-without-building" ]]; then
	SUMMARY_FAILURE_REASON="test_products_validation_failed"
	require_xcode_test_products \
		"$DERIVED_DATA_PATH" \
		"$CONFIGURATION" \
		"$DESTINATION" \
		"$source_fingerprint" \
		"$xcode_identity" \
		"$ROOT_DIR" \
		"$PROJECT_PATH" \
		"$SCHEME"
fi

if [[ "$is_test_action" == "true" ]]; then
	SUMMARY_FAILURE_REASON="ui_session_acquire_failed"
	if ! ui_session_enter "${VOIDDISPLAY_UI_SESSION_WAIT_SECONDS:-600}"; then
		die "Unable to acquire the UI test session."
	fi
	SUMMARY_FAILURE_REASON="test_preflight_failed"
fi

xcode_cmd=(
	xcodebuild
	"-project" "$PROJECT_PATH"
	"-scheme" "$SCHEME"
	"-configuration" "$CONFIGURATION"
	"-derivedDataPath" "$DERIVED_DATA_PATH"
	"-skipPackageUpdates"
	"-onlyUsePackageVersionsFromResolvedFile"
	"-destination" "$DESTINATION"
	"ROOT_DIR=$ROOT_DIR"
	"TOOL_ROOT=$TOOL_ROOT"
)

if [[ -n "$local_cache" ]]; then
	SUMMARY_FAILURE_REASON="cache_checkout_failed"
	mkdir -p "$local_cache"
	# A changing -cas-path invalidates Swift's incremental build plan. The
	# DerivedData owner also owns this slot, including leftovers after SIGKILL.
	cache_slot="$local_cache/build.$(checkpoint_run_fingerprint "$DERIVED_DATA_PATH")"
	if [[ -d "$cache_slot" ]]; then
		rm -rf -- "$cache_slot"
	fi
	mkdir -m 700 "$cache_slot"
	cache_session="$cache_slot"
	xcode_cache_checkout "$local_cache" "$cache_session"
	xcode_cmd+=(
		"COMPILATION_CACHE_ENABLE_CACHING=YES"
		"COMPILATION_CACHE_CAS_PATH=$cache_session/CompilationCache.noindex"
		"COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"
		"SWIFT_ENABLE_PREFIX_MAPPING=YES" "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES"
		"CLANG_ENABLE_PREFIX_MAPPING=YES" "CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES"
		"SWIFT_OTHER_PREFIX_MAPPINGS=\"$ROOT_DIR=/^wt\""
		"CLANG_OTHER_PREFIX_MAPPINGS=\"$ROOT_DIR=/^wt\""
		"COMPILER_INDEX_STORE_ENABLE=NO" "INDEX_ENABLE_DATA_STORE=NO"
	)
fi

# XCTest terminates running instances of the application under test by bundle ID.
# Keep the user's display host and its parent alive during UI runs.
if [[ "$ACTION" == "build-for-testing" || "$is_test_action" == "true" ]]; then
	[[ "$CONFIGURATION" == Debug ]] || die "Isolated UI requires Debug."
	xcode_cmd+=("VOIDDISPLAY_APP_BUNDLE_SUFFIX=.ui-app")
elif [[ "$SIGNING_MODE" == disabled ]]; then
	xcode_cmd+=("VOIDDISPLAY_APP_BUNDLE_SUFFIX=")
fi

if [[ "$is_test_action" == "true" ]]; then
	xcode_cmd+=(
		"VOIDDISPLAY_UI_SESSION_TOKEN=$VOIDDISPLAY_UI_SESSION_TOKEN"
	)
fi

case "$SIGNING_MODE" in
disabled)
	xcode_cmd+=(
		"CODE_SIGNING_ALLOWED=NO"
		"CODE_SIGNING_REQUIRED=NO"
	)
	;;
development)
	xcode_cmd+=(
		"VOIDDISPLAY_APP_BUNDLE_SUFFIX=.acceptance"
		"ENABLE_DEBUG_DYLIB=NO"
		"CODE_SIGNING_ALLOWED=YES"
		"CODE_SIGNING_REQUIRED=YES"
		"CODE_SIGN_STYLE=Manual"
		"DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM_IDENTIFIER"
		"CODE_SIGN_IDENTITY=Apple Development"
		"ENABLE_HARDENED_RUNTIME=YES"
	)
	;;
esac

if [[ "$is_test_action" == "true" ]]; then
	if [[ -e "$RESULT_BUNDLE_PATH" ]]; then
		if [[ "$RESULT_BUNDLE_PATH_EXPLICIT" == "true" ]]; then
			die "Explicit Xcode result bundle already exists: $RESULT_BUNDLE_PATH"
		fi
		rm -rf -- "$RESULT_BUNDLE_PATH"
	fi
	xcode_cmd+=("-resultBundlePath" "$RESULT_BUNDLE_PATH")
	if [[ -n "$TEST_PLAN" ]]; then
		xcode_cmd+=("-testPlan" "$TEST_PLAN")
	fi
	for test_identifier in "${ONLY_TESTING[@]}"; do
		xcode_cmd+=("-only-testing:$test_identifier")
	done
fi

# A failed or interrupted incremental build must never leave old provenance usable.
if [[ "$ACTION" != "test-without-building" ]]; then
	rm -f -- "$(xcode_test_products_manifest_path "$DERIVED_DATA_PATH")"
fi

SUMMARY_FAILURE_REASON="xcodebuild_failed"
if ! : >"$LOG_PATH"; then
	SUMMARY_FAILURE_REASON="build_log_write_failed"
	die "Unable to create the Xcode build log: $LOG_PATH"
fi
XCODEBUILD_LOG_FIFO="$OUT_DIR/xcodebuild-output.$$.fifo"
/usr/bin/mkfifo "$XCODEBUILD_LOG_FIFO" || die "Unable to create the Xcode build log stream: $XCODEBUILD_LOG_FIFO"
tee "$LOG_PATH" <"$XCODEBUILD_LOG_FIFO" &
XCODEBUILD_TEE_PID=$!
set +e
XCODEBUILD_STARTED="true"
"${xcode_cmd[@]}" "$ACTION" >"$XCODEBUILD_LOG_FIFO" 2>&1 &
XCODEBUILD_PID=$!
wait "$XCODEBUILD_PID"
xcode_status=$?
XCODEBUILD_PID=""
finish_xcodebuild_log_stream
tee_status=$?
set -e

if [[ "$tee_status" != "0" ]]; then
	SUMMARY_FAILURE_REASON="build_log_write_failed"
	die "Unable to stream the Xcode build log: $LOG_PATH"
fi
if [[ "$xcode_status" != "0" ]]; then
	if [[ "$is_test_action" == true ]] && ! grep -Eq "Test Case .* started|Assertion Failure" "$LOG_PATH"; then
		if grep -Eq "not authorized to send Apple events|Accessibility access.*denied|not authorized for automation" "$LOG_PATH"; then
			SUMMARY_FAILURE_REASON=environment_automation_failure
		elif grep -Eq "Early unexpected exit, operation never finished bootstrapping|Test crashed with signal kill before establishing connection" "$LOG_PATH"; then
			SUMMARY_FAILURE_REASON=unexplained_runner_exit
		fi
	fi
	die "xcodebuild $ACTION exited with non-zero status: $xcode_status. Log: $LOG_PATH"
fi

SUMMARY_FAILURE_REASON="xcresult_validation_failed"
total_tests="null"
passed_tests="null"
skipped_tests="null"
failed_tests="null"
result_status="not_applicable"
if [[ "$is_test_action" == "true" ]]; then
	test_evidence="$(XCRESULT_TEST_TREE="$OUT_DIR/test-tree.json" xcresult_test_evidence_json "$RESULT_BUNDLE_PATH" "${ONLY_TESTING[@]}")" ||
		die "Xcode test result is not a passing, non-empty run with all requested tests: $RESULT_BUNDLE_PATH"
	test_metrics="$(jq -r '[.total_tests, .passed_tests, .skipped_tests, .failed_tests, .result_status] | @tsv' <<<"$test_evidence")"
	IFS=$'\t' read -r total_tests passed_tests skipped_tests failed_tests result_status <<<"$test_metrics"
fi

SUMMARY_FAILURE_REASON="diagnostic_scan_failed"
scan_xcode_log_for_diagnostics "Xcode $ACTION" "$LOG_PATH"

app_path="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/VoidDisplay.app"
host_path="$app_path/Contents/MacOS/VoidDisplayHost"
SUMMARY_FAILURE_REASON="display_host_verification_failed"
[[ -x "$host_path" ]] || die "Embedded display host is missing or not executable: $host_path"
require_binary_arch "Display host" "$host_path" "$(lipo -archs "$(resolve_app_binary "$app_path")")"
if [[ -n "$local_cache" ]]; then
	SUMMARY_FAILURE_REASON="cache_publish_failed"
	xcode_cache_publish "$local_cache" "$cache_session"
fi
signature_verified="false"
signing_authority=""
if [[ "$SIGNING_MODE" == "development" ]]; then
	app_path="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/VoidDisplay.app"
	SUMMARY_FAILURE_REASON="signature_verification_failed"
	signing_authority="$(development_signing_authority "$app_path")"
	verify_development_signed_app \
		"$app_path" \
		"$DEVELOPMENT_IDENTIFIER" \
		"$DEVELOPMENT_TEAM_IDENTIFIER" \
		"$signing_authority"
	codesign --verify --strict --verbose=2 \
		-R="$(development_requirement_expression "VoidDisplayHost" "$signing_authority")" "$host_path"
	host_metadata="$(codesign -dv --verbose=4 "$host_path" 2>&1)"
	[[ "$(awk -F= '$1 == "TeamIdentifier" { print $2; exit }' <<<"$host_metadata")" == "$DEVELOPMENT_TEAM_IDENTIFIER" ]] ||
		die "Display host signing team differs from the app."
	rg -q '^CodeDirectory .*flags=.*\([^)]*\bruntime\b[^)]*\)' <<<"$host_metadata" ||
		die "Display host does not enable Hardened Runtime."
	signature_verified="true"
fi

SUMMARY_FAILURE_REASON="summary_write_failed"
if [[ "$is_test_action" == "true" ]]; then
	release_ui_test_session
	SUMMARY_FAILURE_REASON="summary_write_failed"
fi
if [[ "$is_test_action" == "true" ]]; then
	write_json_file "$SUMMARY_PATH" \
		--arg status "passed" \
		--arg display_host_path "$host_path" \
		--argjson display_host_verified true \
		--arg reason "passed" \
		--arg action "$ACTION" \
		--arg configuration "$CONFIGURATION" \
		--arg destination "$DESTINATION" \
		--arg log_path "$LOG_PATH" \
		--arg result_bundle "$RESULT_BUNDLE_PATH" \
		--arg result_status "$result_status" \
		--arg signing_mode "$SIGNING_MODE" \
		--arg test_plan "$TEST_PLAN" \
		--argjson only_testing "$ONLY_TESTING_JSON" \
		--argjson total_tests "$total_tests" \
		--argjson passed_tests "$passed_tests" \
		--argjson skipped_tests "$skipped_tests" \
		--argjson failed_tests "$failed_tests" \
		'{status: $status, display_host_path: $display_host_path, display_host_verified: $display_host_verified, reason: $reason, action: $action, configuration: $configuration, destination: $destination, log_path: $log_path, result_bundle: $result_bundle, result_status: $result_status, signing_mode: $signing_mode, test_plan: $test_plan, only_testing: $only_testing, total_tests: $total_tests, passed_tests: $passed_tests, skipped_tests: $skipped_tests, failed_tests: $failed_tests}'
elif [[ "$SIGNING_MODE" == "development" ]]; then
	write_json_file "$SUMMARY_PATH" \
		--arg status "passed" \
		--arg display_host_path "$host_path" \
		--argjson display_host_verified true \
		--arg reason "passed" \
		--arg action "$ACTION" \
		--arg configuration "$CONFIGURATION" \
		--arg destination "$DESTINATION" \
		--arg log_path "$LOG_PATH" \
		--arg signing_mode "$SIGNING_MODE" \
		--arg app_path "$app_path" \
		--arg bundle_identifier "$DEVELOPMENT_IDENTIFIER" \
		--arg team_identifier "$DEVELOPMENT_TEAM_IDENTIFIER" \
		--arg signing_authority "$signing_authority" \
		--arg project_path "$(canonical_existing_path "$(normalize_path "$PROJECT_PATH")")" \
		--argjson signature_verified "$signature_verified" \
		--argjson hardened_runtime_verified true \
		--argjson designated_requirement_verified true \
		'{status: $status, display_host_path: $display_host_path, display_host_verified: $display_host_verified, reason: $reason, action: $action, configuration: $configuration, destination: $destination, log_path: $log_path, signing_mode: $signing_mode, app_path: $app_path, bundle_identifier: $bundle_identifier, team_identifier: $team_identifier, signing_authority: $signing_authority, project_path: $project_path, signature_verified: $signature_verified, hardened_runtime_verified: $hardened_runtime_verified, designated_requirement_verified: $designated_requirement_verified}'
else
	write_json_file "$SUMMARY_PATH" \
		--arg status "passed" \
		--arg display_host_path "$host_path" \
		--argjson display_host_verified true \
		--arg reason "passed" \
		--arg action "$ACTION" \
		--arg configuration "$CONFIGURATION" \
		--arg destination "$DESTINATION" \
		--arg log_path "$LOG_PATH" \
		--arg signing_mode "$SIGNING_MODE" \
		'{status: $status, display_host_path: $display_host_path, display_host_verified: $display_host_verified, reason: $reason, action: $action, configuration: $configuration, destination: $destination, log_path: $log_path, signing_mode: $signing_mode}'
fi
if [[ "$ACTION" == "build-for-testing" ]]; then
	SUMMARY_FAILURE_REASON="test_products_manifest_failed"
	require_source_tree_unchanged "$source_fingerprint" "Xcode build-for-testing" xcode
	write_xcode_test_products "$DERIVED_DATA_PATH" "$CONFIGURATION" "$DESTINATION" \
		"$source_fingerprint" "$xcode_identity" "$ROOT_DIR" "$PROJECT_PATH" "$SCHEME"
fi

SUMMARY_TERMINAL="true"

info "Xcode $ACTION gate passed."
info "Summary: $SUMMARY_PATH"
info "Artifacts: $OUT_DIR"
