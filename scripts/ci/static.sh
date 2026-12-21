#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"

cd "$ROOT_DIR"

check() {
	local began=$SECONDS rc=0
	info "Checking $1"
	"$@" || rc=$?
	info "$1 · $((SECONDS - began))s · exit $rc"
	return "$rc"
}
export ROOT_DIR TOOL_ROOT
check "$TOOL_ROOT/scripts/ci/static_shell.sh"
check "$TOOL_ROOT/scripts/ci/static_workflows.sh"
check "$TOOL_ROOT/scripts/ci/static_project.sh"
check "$TOOL_ROOT/scripts/ci/static_ui_tests.sh"
case "${1:-}" in
"")
	info "Static rules passed."
	exit 0
	;;
--contracts) ;;
*) die "Expected --contracts or no arguments." ;;
esac
check "$TOOL_ROOT/scripts/ci/test_source_fingerprint.sh"
check "$TOOL_ROOT/scripts/ci/test_checkpoint.sh"
check "$TOOL_ROOT/scripts/ci/test_parallel.sh"
check "$TOOL_ROOT/scripts/ci/test_reuse_evidence.sh"
check "$TOOL_ROOT/scripts/ci/test_coverage_evidence.sh"
check "$TOOL_ROOT/scripts/ci/test_ui_test_session.sh"
check "$TOOL_ROOT/scripts/ci/test_ui_smoke_evidence.sh"
check "$TOOL_ROOT/scripts/ci/test_unit_filters.sh"

check node --test "$TOOL_ROOT/scripts/ci/test_verification.mjs" "$TOOL_ROOT/scripts/ci/test_candidate_report.mjs"
check "$TOOL_ROOT/scripts/ci/test_accept_candidate.sh"
check "$TOOL_ROOT/scripts/ci/test_display_host_response.sh"
check "$TOOL_ROOT/scripts/ci/test_signed_acceptance.sh"
check "$TOOL_ROOT/scripts/ci/test_release_evidence.sh"
info "Static gate passed."
