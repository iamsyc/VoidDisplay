#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
cd "$ROOT_DIR"
exec node "$TOOL_ROOT/scripts/ci/classify.mjs" "$@"
