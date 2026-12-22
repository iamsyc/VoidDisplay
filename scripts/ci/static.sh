#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/parallel.sh
source "$TOOL_ROOT/scripts/lib/parallel.sh"

cd "$ROOT_DIR"
case "${1:-}" in
"" | --contracts) ;;
*) die "Expected --contracts or no arguments." ;;
esac

# Each fixture owns its temporary directory. Keep related checks serial within
# a group, including those which exercise cancellation and desktop locking.
run_checks() {
	local name began rc first_failure=0
	for name in "$@"; do
		began=$SECONDS
		rc=0
		info "Checking $name"
		if [[ "$name" == reports ]]; then
			node --test "$TOOL_ROOT/scripts/ci/test_verification.mjs" "$TOOL_ROOT/scripts/ci/test_candidate_report.mjs" || rc=$?
		else
			"$TOOL_ROOT/scripts/ci/$name.sh" || rc=$?
		fi
		info "$name · $((SECONDS - began))s · exit $rc"
		if [[ "$rc" != 0 && "$first_failure" == 0 ]]; then first_failure=$rc; fi
	done
	return "$first_failure"
}

logs="$(make_artifact_dir static)"
project_checks=(static_project static_ui_tests)
if [[ "${1:-}" == --contracts ]]; then project_checks+=(test_accept_candidate); fi
trap parallel_group_cancel EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
parallel_group_begin
parallel_group_start shell "$logs/shell.log" run_checks static_shell static_workflows
parallel_group_start project "$logs/project.log" run_checks "${project_checks[@]}"
if [[ "${1:-}" == --contracts ]]; then
	parallel_group_start filters "$logs/filters.log" run_checks test_unit_filters reports
	parallel_group_start desktop "$logs/desktop.log" run_checks test_ui_smoke_evidence test_ui_test_session test_reuse_evidence test_parallel
	parallel_group_start evidence "$logs/evidence.log" run_checks test_checkpoint test_coverage_evidence \
		test_source_fingerprint test_display_host_response test_signed_acceptance test_release_evidence
fi
result=0
parallel_group_wait "static checks" || result=$?
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
	{
		printf '### Static checks\n\n| Group | Seconds | Exit code |\n| --- | ---: | ---: |\n'
		for index in "${!PARALLEL_JOB_NAMES[@]}"; do
			printf '| %s | %s | %s |\n' "${PARALLEL_JOB_NAMES[$index]}" \
				"$(<"${PARALLEL_JOB_LOGS[$index]}.seconds")" "${PARALLEL_JOB_STATUSES[$index]}"
		done
	} >>"$GITHUB_STEP_SUMMARY"
fi
[[ "$result" == 0 ]] || exit "$result"
for log in "${PARALLEL_JOB_LOGS[@]}"; do
	cat "$log"
done
info "Static gate passed."
