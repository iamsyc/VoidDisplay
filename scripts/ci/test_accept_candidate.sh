#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
mkdir -p "$AI_TMP_DIR"
work="$(mktemp -d "$AI_TMP_DIR/candidate-fixture.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
repo="$work/repository"
bin="$work/bin"
mkdir -p "$repo"/scripts/{ci,lib,dev} "$bin" "$repo/UITests/VoidDisplayUITests"
git -C "$repo" init -q
echo '.ai-tmp/' >"$repo/.gitignore"
cp "$TOOL_ROOT/scripts/lib/integration-tests.json" "$repo/scripts/lib/"
cp "$TOOL_ROOT"/scripts/lib/{candidate_report,verification,release_evidence,source_fingerprint,ui_test_report,ui_test_selection,test_results}.mjs "$repo/scripts/lib/"
cp "$TOOL_ROOT"/scripts/lib/{contract,common,checkpoint,ui_test_session,signed_runtime}.sh "$repo/scripts/lib/"
cp "$TOOL_ROOT"/scripts/ci/{classify.sh,classify.mjs,classification-rules.json} "$repo/scripts/ci/"
cp "$TOOL_ROOT/scripts/dev/accept_candidate.sh" "$repo/scripts/dev/"
# shellcheck disable=SC2016
printf '%s\n' 'require_xcode_build_environment() { :; }' 'select_required_xcode() { [[ "$CASE" != unavailable ]]; }' >"$repo/scripts/lib/xcode.sh"
printf '%s\n' 'final class TestSuite: XCTestCase {' ' func testPanel() {}' '}' >"$repo/UITests/VoidDisplayUITests/Test.swift"
for executable in xcodebuild sw_vers go swift; do
	printf '%s\n' '#!/bin/bash' 'echo "Fixture version"' >"$bin/$executable"
done
printf '%s\n' '#!/bin/bash' 'exit 1' >"$bin/gh"
for name in ci/{test_unit_filters,full_regression,coverage,test_release_evidence,unit} dev/{display_quality_benchmark,build_signed_runtime}; do
	cat >"$repo/scripts/$name.sh" <<'STUB'
#!/bin/bash
set -eu
echo "${0##*/} $UI_SELECTOR $*" >>"$CALLS"
case "$0" in
*ci/unit.sh)
    [[ "$1" == --filter && "$2" == "$(node scripts/lib/test_results.mjs --desktop-filter)" && "$3" == --out-dir && "$#" == 4 ]]
    plan="${4%/*}/plan.json"
    cache=".ai-tmp/test-evidence/unit/desktop"
    mkdir -p "$4" "$cache"
    jq '{run, fingerprint:.unitInput, errors:[], cases:[.scenarios[]|select(.name=="safety")|.cases[]|{id:.,status:"passed"}]}' "$plan" >"$4/test-results.json"
    jq --arg digest "$(shasum -a 256 <"$4/test-results.json" | awk '{print $1}')" --arg results "$4/test-results.json" \
        '{run,case_key:.unitKey,scope_key:"fixture",fingerprint:.unitInput,results:$results,digest:$digest}' "$plan" >"$cache/$(jq -r .unitKey "$plan").json"
    ;;
*full_regression.sh)
    case "$CASE" in
    cancel) exit 130 ;;
    drift) echo drift >>.gitignore ;;
    ui_failure)
        mkdir -p "$4/static-workspace"
        echo static >"$4/completed"
        mkdir -p "$4/unit"
        echo '{"run":"stale"}' >"$4/unit/test-results.json"
        echo '{"swift_test_count":999}' >"$4/unit/unit-summary.json"
        echo '{"status":"failed","phase":"ui"}' >"$4/full-regression-summary.json"
        echo '{"status":"passed","cases":["publish","recovery","missing_architecture","asset_preflight"]}' >"$4/static-workspace/release-fixtures.json"
        ;;
    esac
    exit 1 ;;
*build_signed_runtime.sh)
    mkdir -p "$2/xcode-build"
    echo '{"reason":"signing_preflight_failed"}' >"$2/xcode-build/xcode-summary.json"
    exit 1 ;;
esac
STUB
done
chmod +x "$bin"/* "$repo/scripts"/{ci,dev}/*.sh
git -C "$repo" add .
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
run_fixture() {
	local name="$1"
	shift
	run_root="$repo/.ai-tmp/$name"
	result=0
	env -u VOIDDISPLAY_UI_SESSION_FIXTURE_MODE GITHUB_ACTIONS=false ROOT_DIR="$repo" TOOL_ROOT="$repo" AI_TMP_DIR="$repo/.ai-tmp" \
		CASE="$name" CALLS="$work/$name.calls" UI_SELECTOR=one PATH="$bin:$PATH" \
		"$repo/scripts/dev/accept_candidate.sh" --out-dir "$run_root" "$@" >"$work/$name.log" 2>&1 || result=$?
	local outputs=("$run_root"/runs/run.*)
	out="${outputs[0]}"
	if [[ ! -f "$out/plan.json" ]]; then
		cat "$work/$name.log"
		die "Missing plan"
	fi
}
run_fixture plan --plan-only
[[ "$result" == 0 && ! -e "$work/plan.calls" ]]
jq -e '.range.base==null and .risks.display and .risks.media and .risks.release and (has("iterations")|not) and .ui=="VoidDisplayUITests"' "$out/plan.json" >/dev/null
(
	mkdir -p "$repo/.ai-tmp/signed-runtime/current"
	exec 8>>"$repo/.ai-tmp/signed-runtime/current/.signed.lock"
	/usr/bin/lockf -s -t 0 8
	run_fixture busy --stage sharing
	grep -q '^unit.sh .* --filter ' "$work/busy.calls"
	jq -e '[.checks[]|select(.name=="desktop_build")|.status]==["passed"] and
	    any(.checks[]; .name=="signed_output" and .status=="blocked")' "$out/report.json" >/dev/null
	jq -e '.failures==[]' "$repo"/.ai-tmp/test-evidence/candidate/*.jsonl >/dev/null
)
run_fixture partial --stage sharing
[[ "$result" != 0 ]]
jq -e '.local=="incomplete" and .supplemental.stage=="sharing" and .supplemental.status=="incomplete"' "$out/report.json" >/dev/null
[[ "$(wc -l <"$work/partial.calls")" -eq 1 ]] || die "Supplement ran unrelated checks."
grep -q '^build_signed_runtime.sh ' "$work/partial.calls"
key="$(jq -r .unitKey "$out/plan.json")"
marker="$repo/.ai-tmp/test-evidence/unit/failures/$key/late.json"
mkdir -p "${marker%/*}"
jq '{failed:[.cases[0].id]}' "$out/safety.json" >"$marker"
run_fixture unsafe --stage native
[[ "$result" != 0 && ! -e "$work/unsafe.calls" ]]
jq -e 'any(.checks[]; .name=="safety" and .status=="blocked")' "$out/report.json" >/dev/null
rm "$marker"
echo ' ' >>"$(jq -r .results "$repo/.ai-tmp/test-evidence/unit/desktop/$key.json")"
run_fixture stale --stage single
grep -q '^unit.sh .* --filter ' "$work/stale.calls" || die "Reused altered safety evidence."
run_fixture unavailable
[[ "$result" != 0 && "$(wc -l <"$work/unavailable.calls")" -eq 1 ]]
grep -q '^test_release_evidence.sh ' "$work/unavailable.calls"
jq -e '.first_failure.reason=="xcode_or_swift_unavailable"' "$out/report.json" >/dev/null
run_fixture incomplete
[[ "$result" != 0 && "$(grep -c '^full_regression.sh VoidDisplayUITests ' "$work/incomplete.calls")" == 1 ]]
if grep -q "^coverage.sh " "$work/incomplete.calls"; then die "Used an unverified unit export."; fi
[[ "$(grep '^display_quality_benchmark.sh ' "$work/incomplete.calls")" == "display_quality_benchmark.sh VoidDisplayUITests --size 1080p --fps 60 --seconds 10 --rounds 1 --output $out/encoder" ]]
jq -e '.local=="incomplete" and any(.checks[]; .name=="signed" and .status=="blocked") and
    any(.checks[]; .name=="release" and .reason=="missing_static_evidence") and
    any(.checks[]; .name=="desktop" and .status=="not_run")' "$out/report.json" >/dev/null || {
	cat "$work/incomplete.log"
	die "Incomplete evidence did not block live acceptance."
}
run_fixture ui_failure
[[ "$result" != 0 ]]
if grep -q '^test_release_evidence.sh ' "$work/ui_failure.calls"; then die "Release fixtures ran twice after a UI failure."; fi
jq -e '.unit_run==null and .counts.swift==null and any(.checks[]; .name=="release" and .reason=="verified_in_static")' "$out/results.json" >/dev/null
for mode in cancel drift; do
	run_fixture "$mode"
	if [[ "$result" == 0 ]] || grep -q '^coverage.sh ' "$work/$mode.calls"; then die "Candidate continued after $mode"; fi
	jq -e '.local=="incomplete" and any(.checks[]; .name=="regression" and .status=="interrupted")' "$out/report.json" >/dev/null
done
# Exercise the real shell handoff without obtaining a desktop or running an app.
revision="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit --allow-empty -qm candidate
baseline="$repo/.ai-tmp/signed-runtime/baselines/$revision"
mkdir -p "$baseline"
jq -n --arg revision "$revision" '{revision:$revision,clean_source:true,status:"passed",bundle_identifier:"com.developerchen.voiddisplay.acceptance",
    source_fingerprint:("a"*64),app_sha256:("b"*64),host_sha256:("c"*64)}' >"$baseline/signed-runtime-summary.json"
cat >"$repo/scripts/lib/signed_runtime.sh" <<'STUB'
verify_signed_runtime() {
    if [[ "$CASE" == invalid && "$1" == */baselines/* ]]; then die "Unverified reference"; fi
    signed_output_validate "$1"
}
ui_session_enter() { :; }
STUB
cat >"$bin/fail-protection" <<'STUB'
#!/bin/bash
set -eu
proof=(.ai-tmp/"$CASE"/runs/run.*/safety.json)
failures=".ai-tmp/test-evidence/unit/failures/$(jq -er .case_key "${proof[0]}")"
mkdir -p "$failures"
jq '{failed:[.cases[0].id]}' "${proof[0]}" >"$failures/late.json"
STUB
cat >"$repo/scripts/dev/build_signed_runtime.sh" <<'STUB'
#!/bin/bash
set -eu
reference=(.ai-tmp/signed-runtime/baselines/*/signed-runtime-summary.json)
if [[ "$CASE" == replaced ]]; then echo ' ' >>"${reference[0]}"; fi
if [[ "$CASE" == late_safety ]]; then fail-protection; fi
jq '.app_sha256=("d"*64) | .signing_authority="Apple Development: fixture"' "${reference[0]}" >"$2/signed-runtime-summary.json"
STUB
cat >"$bin/swift" <<'STUB'
#!/bin/bash
if [[ "$*" == "build --show-bin-path" ]]; then dirname "$0"; fi
STUB
cat >"$bin/DesktopAcceptance" <<'STUB'
#!/bin/bash
set -eu
echo "$6" >>"$CALLS"
if [[ "$CASE" == between_stages && "$6" == single ]]; then fail-protection; fi
clean='{"resources_released":true,"configuration_unchanged":true,"count_unchanged":true,"primary_unchanged":true,"before_count":1,"after_count":1}'
jq -n --arg stage "$6" --argjson cleanup "$clean" \
    '{stage:$stage,status:"passed",reason:"passed",entered:true,cleanup:$cleanup,app_sha256:("d"*64)}' >"$4.partial"
if [[ "$6" != media ]]; then mv "$4.partial" "$4"; exit 0; fi
[[ "$7" == --baseline ]]
case "$CASE" in
reference_only) jq '.status="unknown"|.reason="incomplete"' "$4.partial" >"$4"; exit 1 ;;
crash) exit 134 ;;
write_failure) exit 1 ;;
performance)
    jq '.status="failed"|.reason="media_investigation_required"|.media_sessions=[
        {app_sha256:("b"*64),status:"passed",entered:true,cleanup:.cleanup},
        {app_sha256:.app_sha256,status:"passed",entered:true,cleanup:.cleanup}]' "$4.partial" >"$4"
    exit 1 ;;
esac
STUB
printf '%s\n' '#!/bin/bash' 'echo native >>"$CALLS"' >"$repo/scripts/dev/verify_display_host.sh"
chmod +x "$bin/DesktopAcceptance" "$bin/fail-protection" "$repo/scripts/dev/verify_display_host.sh"
for mode in reference_only crash write_failure performance replaced invalid occupied; do
	if [[ "$mode" == occupied ]]; then
		exec 8>>"$baseline/.signed.lock"
		/usr/bin/lockf -s -t 0 8
	fi
	run_fixture "$mode" --stage desktop --media-reference "$revision"
	[[ "$result" != 0 ]]
	if [[ "$mode" == replaced || "$mode" == invalid || "$mode" == occupied ]]; then
		case "$mode" in
		replaced) reason=media_reference_changed ;;
		invalid) reason=invalid_signature ;;
		occupied)
			reason=resource_busy
			exec 8>&-
			;;
		esac
		jq -e --arg reason "$reason" 'any(.checks[]; .name=="baseline_output" and .reason==$reason) and
		    any(.checks[]; .name=="media" and .status=="not_run")' "$out/report.json" >/dev/null
		[[ "$(cat "$work/$mode.calls")" == $'single\ndual\nsharing\nnative' ]] || die "Reference failure affected independent checks."
		continue
	fi
	grep -qx media "$work/$mode.calls"
	if [[ "$mode" == performance ]]; then
		[[ "$(grep -cx native "$work/$mode.calls")" == 1 ]]
		jq -e 'any(.checks[]; .name=="media" and .reason=="media_investigation_required")' "$out/report.json" >/dev/null
	elif grep -qx native "$work/$mode.calls"; then
		die "Continued after incomplete media cleanup: $mode"
	fi
done
run_fixture late_safety --stage sharing
[[ "$result" != 0 && ! -e "$work/late_safety.calls" ]] || die "Desktop ran after a protection failure during the build."
jq -e 'any(.checks[]; .name=="sharing" and .reason=="protection_unverified") and
    any(.errors[]; .stage=="safety" and .reason=="unresolved_prior_failure")' "$out/report.json" >/dev/null
rm "$repo/.ai-tmp/test-evidence/unit/failures/$(jq -er .case_key "$out/safety.json")/late.json"
run_fixture between_stages --stage desktop --media-reference "$revision"
[[ "$result" != 0 && "$(cat "$work/between_stages.calls")" == single ]] || die "Continued after protection failed during single."
jq -e 'any(.checks[]; .name=="dual" and .reason=="protection_unverified")' "$out/report.json" >/dev/null
info "Candidate plan, reduced evidence, missing signing, cancellation and drift fixtures passed."
