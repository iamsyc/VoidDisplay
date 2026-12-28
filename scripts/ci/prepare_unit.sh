#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"
# shellcheck source=scripts/lib/parallel.sh
source "$TOOL_ROOT/scripts/lib/parallel.sh"

# Xcode selection needs only the runner's system tools. Keep its identity in
# this shell and wait for the pinned tools before publishing either output.
trap parallel_group_cancel EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
parallel_group_begin
parallel_group_start_streamed tools "$AI_TMP_DIR/unit-bootstrap.log" "$TOOL_ROOT/scripts/dev/bootstrap.sh" --profile unit
selected=true
select_required_xcode || selected=false
parallel_group_wait "unit tools"
[[ "$selected" == true ]] || die "Unit toolchain unavailable."

version="$(awk 'NR==1{print $2}' <<<"$SELECTED_XCODE_IDENTITY")"
build="$(awk 'NR==2{print $3}' <<<"$SELECTED_XCODE_IDENTITY")"
[[ -n "$build" ]] || die "Missing Xcode build number."
printf 'DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR" >>"$GITHUB_ENV"
printf 'xcode_cache_suffix=xcode-%s-%s\n' "$version" "$build" >>"$GITHUB_OUTPUT"
