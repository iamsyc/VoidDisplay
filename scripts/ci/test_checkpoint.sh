#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"

require_command git jq mktemp rg shasum
mkdir -p "$AI_TMP_DIR"
fixture_root="$(mktemp -d "$AI_TMP_DIR/checkpoint.XXXXXX")"
trap 'rm -rf "$fixture_root"' EXIT

real_tool_root="$TOOL_ROOT"
fixture_repository="$fixture_root/repository"
fixture_tool_root="$fixture_repository"
split_tool_root="$fixture_root/split-tool-root"
fixture_out="$fixture_root/out"
fixture_counts="$fixture_root/counts"
fixture_bin="$fixture_root/bin"
mkdir -p \
	"$fixture_repository" \
	"$fixture_tool_root/scripts/lib" \
	"$fixture_tool_root/scripts/ci" \
	"$split_tool_root" \
	"$fixture_counts" \
	"$fixture_bin"

git -C "$fixture_repository" init -q
printf '.ai-tmp/\n' >"$fixture_repository/.gitignore"
git -C "$fixture_repository" config user.email checkpoint-fixture@example.invalid
git -C "$fixture_repository" config user.name checkpoint-fixture
printf 'initial\n' >"$fixture_repository/tracked.txt"
git -C "$fixture_repository" add tracked.txt
git -C "$fixture_repository" commit -qm initial

write_fixture_executable() {
	local executable_path="$1"
	shift

	printf '%s\n' "$@" >"$executable_path"
	chmod +x "$executable_path"
}

for helper_name in contract common artifacts parallel checkpoint ui_test_session; do
	ln -s "$real_tool_root/scripts/lib/$helper_name.sh" "$fixture_tool_root/scripts/lib/$helper_name.sh"
done
for helper_name in source_fingerprint test_results ui_test_report verification; do
	ln -s "$real_tool_root/scripts/lib/$helper_name.mjs" "$fixture_tool_root/scripts/lib/$helper_name.mjs"
done
ln -s "$fixture_tool_root/scripts" "$split_tool_root/scripts"

declare -F require_repository_tool_root >/dev/null ||
	die "Repository tool-root guard is missing."
if (
	ROOT_DIR="$fixture_repository"
	TOOL_ROOT="$split_tool_root"
	require_repository_tool_root "Fixture resume"
) >/dev/null 2>&1; then
	die "Repository tool-root guard accepted a split tool root."
fi

write_fixture_executable "$fixture_tool_root/scripts/lib/architecture.sh" \
	'#!/usr/bin/env bash' \
	'xcode_destination_for_arch() { printf '\''platform=macOS,arch=%s\n'\'' "$1"; }'
cp "$real_tool_root/scripts/lib/xcode.sh" "$fixture_tool_root/scripts/lib/xcode.sh"
printf '%s\n' \
	'select_required_xcode() { SELECTED_XCODE_IDENTITY="$(xcodebuild -version)"; SELECTED_SWIFT_IDENTITY="$(swift --version)"; }' \
	'xcode_test_products_exist() { return 0; }' \
	>>"$fixture_tool_root/scripts/lib/xcode.sh"
cp "$real_tool_root/scripts/lib/xcresult.sh" "$fixture_tool_root/scripts/lib/xcresult.sh"
echo 'xcresult_test_evidence_valid() { return 0; }' >>"$fixture_tool_root/scripts/lib/xcresult.sh"
write_fixture_executable "$fixture_tool_root/scripts/lib/release_binaries.sh" \
	'#!/usr/bin/env bash' \
	'validate_release_app_binaries() { return 0; }'

command_runner="$fixture_tool_root/scripts/ci/command-runner.sh"
write_fixture_executable "$command_runner" \
	'#!/usr/bin/env bash' \
	'set -euo pipefail' \
	'script_name="${0##*/}"' \
	'bump_count() {' \
	'  local count_path="$FULL_REGRESSION_FIXTURE_COUNTS/$1.count"' \
	'  local count=0' \
	'  [[ ! -f "$count_path" ]] || count="$(<"$count_path")"' \
	'  printf '\''%s\n'\'' "$((count + 1))" >"$count_path"' \
	'}' \
	'case "$script_name" in' \
	'  static.sh)' \
	'    bump_count static
    mkdir -p "$AI_TMP_DIR"
    echo passed >"$AI_TMP_DIR/release-fixtures.json"' \
	'    printf '\''[INFO] Static gate passed.\n'\''' \
	'    ;;' \
	'  unit.sh)' \
	'    bump_count unit' \
	'    out_dir=""; race=false; coverage=NO
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --out-dir) out_dir="$2"; shift 2 ;;
        --go-race) race=true; shift ;;
        --receipt) echo "{}" >"$2"; shift 2 ;;
        --enable-code-coverage) coverage="$2"; shift 2 ;;
        *) exit 1 ;;
      esac
    done
    [[ "$race" == true && "$coverage" == YES ]] || exit 1' \
	'    mkdir -p "$out_dir"' \
	'    for name in tests.xml discovered.txt; do echo "fixture" >"$out_dir/$name"; done
    echo "{}" >"$out_dir/coverage.json"
    echo "{\"mode\":\"full\",\"coverage\":\"YES\",\"errors\":[],\"cases\":[{\"id\":\"FilterTests.RequestedSuite/sharedName()\",\"status\":\"passed\"}]}" >"$out_dir/test-results.json"' \
	'    for log_name in swift javascript go; do printf '\''passed\n'\'' >"$out_dir/$log_name.log"; done' \
	'    jq -n --arg raw "$out_dir" --arg swift_log "$out_dir/swift.log" --arg javascript_log "$out_dir/javascript.log" --arg go_log "$out_dir/go.log" '\''{status: "passed", scope_key:"fake-unit", case_key:"fake-cases", raw:$raw, swift_test_count: 1, javascript_test_count: 1, go_package_count: 1, go_race: true, swift_log: $swift_log, javascript_log: $javascript_log, go_log: $go_log}'\'' >"$out_dir/unit-summary.json"' \
	'    ;;' \
	'  xcode.sh | ui_smoke.sh)' \
	'    action=""; destination=""; derived_data=""; out_dir=""; selector=""' \
	'    while [[ $# -gt 0 ]]; do' \
	'      case "$1" in' \
	'        --action) action="$2"; shift 2 ;;' \
	'        --build-only) action="build-for-testing"; shift ;;' \
	'        --rerun) bump_count ui-rerun; shift ;;' \
	'        --destination) destination="$2"; shift 2 ;;' \
	'        --derived-data-path) derived_data="$2"; shift 2 ;;' \
	'        --out-dir) out_dir="$2"; shift 2 ;;' \
	'        --only-testing) selector="$2"; shift 2 ;;' \
	'        *) shift ;;' \
	'      esac' \
	'    done' \
	'    mkdir -p "$out_dir"' \
	'    printf '\''passed\n'\'' >"$out_dir/xcode.log"' \
	'    derived_data="${derived_data:-$out_dir/DerivedData}"' \
	'    if [[ "$action" == "build-for-testing" ]]; then' \
	'      bump_count preflight-xcode
      if [[ "${FIXTURE_DRIFT:-no}" == yes ]]; then echo drift >>"$ROOT_DIR/tracked.txt"; fi
      if [[ "${FIXTURE_CANCEL:-no}" == yes ]]; then exit 130; fi' \
	'      mkdir -p "$derived_data/Build/Products/Debug/VoidDisplay.app"
      echo manifest >"$derived_data/Build/Products/voiddisplay-test-products.json"' \
	'      jq -n --arg action "$action" --arg destination "$destination" --arg log_path "$out_dir/xcode.log" '\''{status: "passed", action: $action, destination: $destination, log_path: $log_path}'\'' >"$out_dir/xcode-summary.json"' \
	'      jq -n --arg derived_data "$derived_data" '\''{status: "passed", build_only: true, test_evidence_reused: false, derived_data_path: $derived_data}'\'' >"$out_dir/ui-smoke-summary.json"' \
	'    else' \
	'      bump_count ui' \
	'      [[ "${FIXTURE_BLOCK_UI:-no}" != yes ]] || exit 75' \
	'      mkdir -p "$out_dir/Result.xcresult" "$derived_data/Build/Products"
      echo ok >"$out_dir/Result.xcresult/events"
      echo report >"$out_dir/ui-test-report.json"
      echo manifest >"$derived_data/Build/Products/voiddisplay-test-products.json"' \
	'      jq -n --arg destination "$destination" --arg derived_data "$derived_data" --arg selector "$selector" --arg result_bundle "$out_dir/Result.xcresult" '\''{status: "passed", action: "test-without-building", derived_data_path:$derived_data, build_only: false, destination: $destination, only_testing: [$selector], result_status: "Passed", total_tests: 1, passed_tests: 1, skipped_tests: 0, failed_tests: 0, result_bundle: $result_bundle}'\'' >"$out_dir/ui-smoke-summary.json"' \
	'    fi' \
	'    ;;' \
	'  release_smoke.sh)
    bump_count release
    if [[ "${FIXTURE_FAIL_RELEASE:-no}" == yes ]]; then exit 9; fi
    while [[ $# -gt 0 ]]; do case "$1" in --out-dir) out_dir="$2"; shift 2 ;; *) shift ;; esac; done
    mkdir -p "$out_dir/app/Contents/MacOS"
    echo bin >"$out_dir/app/Contents/MacOS/VoidDisplay"
    echo bin >"$out_dir/app/Contents/MacOS/VoidDisplayHost"
    echo log >"$out_dir/release.log"
    echo "{\"status\":\"passed\",\"arch\":\"arm64\",\"label\":\"arm64\",\"app_path\":\"$out_dir/app\",\"log_path\":\"$out_dir/release.log\"}" >"$out_dir/release-smoke-summary.json"
    ;;' \
	'esac'
for script_name in static.sh unit.sh xcode.sh ui_smoke.sh release_smoke.sh; do
	ln -s "$command_runner" "$fixture_tool_root/scripts/ci/$script_name"
done

tool_runner="$fixture_bin/tool-runner"
write_fixture_executable "$tool_runner" \
	'#!/usr/bin/env bash' \
	'case "${0##*/}" in' \
	'  xcodebuild) printf '\''Xcode 27.2\nBuild version Fixture\n'\'' ;;' \
	'  swift) printf '\''Swift version 6.4\n'\'' ;;' \
	'  go) printf '\''go version go1.fixture darwin/arm64\n'\'' ;;' \
	'  node) printf '\''vfixture\n'\'' ;;' \
	'  sw_vers) printf '\''15.6\n'\'' ;;' \
	'  *) exit 0 ;;' \
	'esac'
for command_name in xcodebuild swift go sw_vers codesign lipo xcrun; do
	ln -s "$tool_runner" "$fixture_bin/$command_name"
done

run_env=(
	env
	ROOT_DIR="$fixture_repository"
	TOOL_ROOT="$fixture_tool_root"
	AI_TMP_DIR="$fixture_root/ai-tmp"
	FULL_REGRESSION_FIXTURE_COUNTS="$fixture_counts"
	PATH="$fixture_bin:$PATH"
)
run_args=(
	--out-dir "$fixture_out"
	--destination "platform=macOS,arch=arm64"
)
full_regression_script="$real_tool_root/scripts/ci/full_regression.sh"

# A daily UI selector must reach only the requested UI journey.
mkdir "$fixture_root/selected-counts"
"${run_env[@]}" FULL_REGRESSION_FIXTURE_COUNTS="$fixture_root/selected-counts" \
	"$real_tool_root/scripts/dev/validate.sh" --ui-selector VoidDisplayUITests/Fixture/testWindow \
	--out-dir "$fixture_root/selected" >"$fixture_root/selector.log" 2>&1
[[ "$(ls "$fixture_root/selected-counts")" == ui.count && "$(<"$fixture_root/selected-counts/ui.count")" == 1 ]] ||
	die "A focused UI check started unrelated gates."
jq -e '.only_testing==["VoidDisplayUITests/Fixture/testWindow"]' "$fixture_root/selected/ui-smoke/ui-smoke-summary.json" >/dev/null

if "${run_env[@]}" "$real_tool_root/scripts/ci/stability.sh" >"$fixture_root/manual.log" 2>&1; then
	die "Manual stress testing accepted an implicit iteration count."
fi
grep -q -- '--iterations' "$fixture_root/manual.log" || die "Manual stress testing must require --iterations."

if "${run_env[@]}" FIXTURE_FAIL_RELEASE=yes "$full_regression_script" "${run_args[@]}" >"$fixture_root/first.log" 2>&1; then
	die "Fixture expected postflight to fail after UI completed."
fi
jq -e \
	'.stages.unit.status == "passed"
	and .stages.ui.status == "passed"
	and .stages["release-smoke-arm64"] == null' \
	"$fixture_out/full-regression-checkpoint.json" >/dev/null ||
	die "Postflight failure did not preserve completed preflight and UI markers."

if "${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/diagnostic.log" 2>&1; then
	die "A postflight rerun hid the first failure."
fi
grep -q "Unresolved first failure: postflight" "$fixture_root/diagnostic.log" || die "Lost initial failure."
# Only independent checks may resume while the release failure is unresolved.
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" --skip-release-smoke >"$fixture_root/resume.log" 2>&1 ||
	die "Could not reuse independent checks after the postflight failure."
[[ "$(<"$fixture_counts/ui.count")" == 1 && "$(<"$fixture_counts/unit.count")" == 1 && "$(<"$fixture_counts/release.count")" == 2 ]] ||
	die "Only the failed release gate should have rerun for diagnosis."
jq -e '.status == "passed" and .release_smoke_enabled == false and .resumed_stages == ["static", "unit", "xcode-preflight", "ui"]' \
	"$fixture_out/full-regression-summary.json" >/dev/null ||
	die "Resume summary did not identify the reused preflight and UI stages."

if "${run_env[@]}" XCODE_XCCONFIG_FILE="$fixture_root/external.xcconfig" \
	"$full_regression_script" "${run_args[@]}" >"$fixture_root/xcconfig.log" 2>&1; then
	die "Full regression resumed cached stages with an external xcconfig."
fi
jq -e '.status == "failed" and .phase == "build_input_rejected"' \
	"$fixture_out/full-regression-summary.json" >/dev/null ||
	die "External xcconfig rejection left stale full regression success evidence."
[[ "$(<"$fixture_counts/ui.count")" == "1" ]] || die "Rejected xcconfig executed UI tests."
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" --skip-release-smoke >"$fixture_root/after-rejection.log" 2>&1 ||
	die "Normal full regression did not resume after rejecting the xcconfig."
jq -e '.status == "passed" and .resumed_stages == ["static", "unit", "xcode-preflight", "ui"]' \
	"$fixture_out/full-regression-summary.json" >/dev/null ||
	die "External xcconfig rejection discarded valid full regression checkpoints."

printf 'changed\n' >"$fixture_repository/tracked.txt"
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/source-change.log" 2>&1 ||
	die "Fixture failed after a source change."
[[ "$(<"$fixture_counts/ui.count")" == "2" ]] ||
	die "Source change reused stale UI evidence."

"${run_env[@]}" "$full_regression_script" "${run_args[@]}" --restart >"$fixture_root/restart.log" 2>&1 ||
	die "Fixture restart failed."
[[ "$(<"$fixture_counts/ui.count")" == "3" ]] ||
	die "Restart did not discard completed stage markers."
[[ "$(<"$fixture_counts/ui-rerun.count")" == "1" ]] || die "Restart did not bypass cached UI evidence."

printf 'invalid checkpoint\n' >"$fixture_out/full-regression-checkpoint.json"
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/corrupt.log" 2>&1 ||
	die "Fixture did not recover from a corrupt checkpoint."
[[ "$(<"$fixture_counts/ui.count")" == "4" ]] ||
	die "Corrupt checkpoint reused completed UI evidence."
jq -e '.stages.unit.status == "passed" and .stages.ui.status == "passed" and .stages["release-smoke-arm64"].status == "passed"' \
	"$fixture_out/full-regression-checkpoint.json" >/dev/null ||
	die "Checkpoint was not rebuilt after corruption."

before="$(<"$fixture_counts/unit.count")"
marker="$fixture_repository/.ai-tmp/test-evidence/failures/fake-unit"
echo "unit prior failure" >"$marker"
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/unit-prior.log" 2>&1
[[ "$(<"$fixture_counts/unit.count")" == "$((before + 1))" ]] || die "Reused invalidated unit evidence."
rm -f "$marker"

# A passing full unit checkpoint predates a failing targeted rerun.
marker="$fixture_repository/.ai-tmp/test-evidence/unit/failures/fake-cases/targeted.json"
mkdir -p "${marker%/*}"
echo '{"failed":["FilterTests.RequestedSuite/sharedName()"]}' >"$marker"
before="$(<"$fixture_counts/unit.count")"
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/targeted-prior.log" 2>&1
[[ "$(<"$fixture_counts/unit.count")" == "$((before + 1))" ]] || die "A cached full unit run masked a later targeted failure."
grep -Fq 'Unresolved unit failure: FilterTests.RequestedSuite/sharedName()' "$fixture_root/targeted-prior.log"
echo '{"run":"timeout","failed":[],"swift_scope":{"entered":true,"filters":["RequestedSuite/sharedName"]}}' >"$marker"
before="$(<"$fixture_counts/unit.count")"
"${run_env[@]}" "$full_regression_script" "${run_args[@]}" >"$fixture_root/timeout-prior.log" 2>&1
[[ "$(<"$fixture_counts/unit.count")" == "$((before + 1))" ]] || die "A cached full unit run masked a later timeout."
grep -Fq 'Unresolved unit failure: FilterTests.RequestedSuite/sharedName()' "$fixture_root/timeout-prior.log"
rm -f "$marker"

# An independently run selector can fail after a complete target was cached.
failure_root="$fixture_repository/.ai-tmp/test-evidence/ui/failures"
# shellcheck disable=SC2016
key="$("${run_env[@]}" bash -ec '
	source "$TOOL_ROOT/scripts/lib/contract.sh"
	source "$TOOL_ROOT/scripts/lib/checkpoint.sh"
	checkpoint_ui_key "$(source_tree_fingerprint xcode)" "$(xcodebuild -version)" "platform=macOS,arch=arm64"
')"
mkdir -p "$failure_root/$key"
printf '%s\n' '{"selectors":["VoidDisplayUITests/Home/testFailed"]}' >"$failure_root/$key/failed.json"
if "${run_env[@]}" FIXTURE_BLOCK_UI=yes "$full_regression_script" "${run_args[@]}" >"$fixture_root/prior.log" 2>&1; then
	die "A cached full target masked a later selector failure."
fi
[[ "$(<"$fixture_counts/ui.count")" == "5" ]] || die "The prior selector failure was not checked."

release_count="$(<"$fixture_counts/release.count")"
if "${run_env[@]}" FIXTURE_BLOCK_UI=yes "$full_regression_script" --out-dir "$fixture_out" --restart >"$fixture_root/blocked.log" 2>&1; then
	die "A blocked UI was marked passed."
fi
release_count=$((release_count + 1))
[[ "$(<"$fixture_counts/release.count")" == "$release_count" ]] || die "Release did not run exactly once after blocked UI."
jq -e '.status == "failed" and .phase == "resource_busy"' "$fixture_out/full-regression-summary.json" >/dev/null || {
	jq '{expected:"resource_busy",actual:.phase,status}' "$fixture_out/full-regression-summary.json" >&2
	die "UI contention was incorrectly classified."
}

# Replacing only the Release app must not repeat unit tests. Lost raw results must.
before="$(<"$fixture_counts/unit.count")"
echo changed >"$fixture_out/release-smoke-arm64/app/Contents/MacOS/VoidDisplay"
"${run_env[@]}" "$full_regression_script" --out-dir "$fixture_out" --skip-ui-tests --skip-xcode-preflight >"$fixture_root/binary.log" 2>&1
release_count=$((release_count + 1))
[[ "$(<"$fixture_counts/unit.count")" == "$before" && "$(<"$fixture_counts/release.count")" == "$release_count" ]] ||
	die "Release invalidation must not invalidate unrelated unit tests."
for raw in tests.xml go.log coverage.json; do
	rm "$fixture_out/unit/$raw"
	"${run_env[@]}" "$full_regression_script" --out-dir "$fixture_out" --skip-ui-tests --skip-xcode-preflight >"$fixture_root/missing.log" 2>&1
	before=$((before + 1))
	[[ "$(<"$fixture_counts/unit.count")" == "$before" && "$(<"$fixture_counts/release.count")" == "$release_count" ]] ||
		die "Missing unit evidence ($raw) did not invalidate just its checkpoint."
done
for interruption in FIXTURE_CANCEL FIXTURE_DRIFT; do
	if "${run_env[@]}" "$interruption=yes" "$full_regression_script" "${run_args[@]}" --restart >"$fixture_root/$interruption.log" 2>&1; then
		die "Continued after $interruption"
	fi
	[[ "$(<"$fixture_counts/release.count")" == "$release_count" ]] || die "Postflight ran after $interruption."
done

info "Checkpoint contract passed."
