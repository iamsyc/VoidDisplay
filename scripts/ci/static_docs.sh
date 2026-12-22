#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"

# Signed acceptance instructions are shared by the agent and both development guides.
check_signed_acceptance() {
	local file="$1" required
	shift
	for required in 'scripts/dev/build_signed_runtime.sh' 'signed-runtime-summary.json' 'Xcode Personal Team' "$@"; do
		if ! grep -Fq -- "$required" "$TOOL_ROOT/$file"; then
			contract_die "$file must document signed acceptance: $required"
		fi
	done
}

check_signed_acceptance AGENTS.md 'Do not substitute an unsigned or ad hoc build'
check_signed_acceptance docs/testing/testing-strategy.md '不进入 CI、Release 或公开分发'
check_signed_acceptance README.md
check_signed_acceptance README.zh-CN.md
