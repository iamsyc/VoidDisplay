#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/ui_test_session.sh
source "$TOOL_ROOT/scripts/lib/ui_test_session.sh"
# shellcheck source=scripts/lib/signed_runtime.sh
source "$TOOL_ROOT/scripts/lib/signed_runtime.sh"

mkdir -p "$AI_TMP_DIR"
fixture="$(mktemp -d "$AI_TMP_DIR/signed.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
root="$fixture/acceptance"
app="$root/xcode-build/DerivedData/Build/Products/Debug/VoidDisplay.app"
host="$app/Contents/MacOS/VoidDisplayHost"
summary="$root/signed-runtime-summary.json"
mkdir -p "$app/Contents/MacOS"
echo application >"$app/Contents/MacOS/VoidDisplay"
echo host >"$host"
export VOIDDISPLAY_DEVELOPMENT_TEAM_IDENTIFIER=TEAM
jq -n --arg app "$app" --arg host "$host" \
	--arg binary "$(shasum -a 256 <"$app/Contents/MacOS/VoidDisplay" | awk '{print $1}')" \
	--arg helper "$(shasum -a 256 <"$host" | awk '{print $1}')" \
	'{status:"passed",bundle_identifier:"com.developerchen.voiddisplay.acceptance",team_identifier:"TEAM",
      signing_authority:"Apple Development: Fixture",app_path:$app,display_host_path:$host,app_sha256:$binary,host_sha256:$helper,
      source_fingerprint:"source"}' >"$summary"
hash() { shasum -a 256 <"$summary" | awk '{print $1}'; }
verify_development_signed_app() { [[ "$4" == "Apple Development: Fixture" ]] || exit 1; }
development_requirement_expression() { echo fixture; }
codesign() {
	[[ "${MISSING_CERT:-}" != yes ]] || return 1
	echo TeamIdentifier=TEAM
}
(
	signed_output_enter "$root"
	expected="$(hash)"
	verify_signed_runtime "$root" source "$expected"
	ln -s "$root" "$fixture/alias"
	if env -u VOIDDISPLAY_SIGNED_ROOT -u VOIDDISPLAY_SIGNED_TOKEN \
		"$TOOL_ROOT/scripts/dev/build_signed_runtime.sh" --out-dir "$fixture/alias" --unsupported 2>/dev/null; then
		die "A competing writer entered the restart gap."
	fi
	[[ "$(hash)" == "$expected" ]] || die "Contender changed signed evidence."
	ln -s "$root/xcode-build" "$fixture/build-alias"
	local_summary="$root/xcode-build/xcode-summary.json"
	echo original >"$local_summary"
	for dir in "$root/xcode-build/" "$fixture/build-alias"; do
		if env -u VOIDDISPLAY_SIGNED_ROOT -u VOIDDISPLAY_SIGNED_TOKEN "$TOOL_ROOT/scripts/ci/xcode.sh" \
			--out-dir "$dir" --signing development --action unsupported >/dev/null 2>&1; then die "Aliased signed build was accepted."; fi
		[[ "$(<"$local_summary")" == original ]] || die "Alias bypassed the output lock."
	done
	if "$TOOL_ROOT/scripts/ci/xcode.sh" --out-dir "$fixture/ordinary" --action unsupported \
		--derived-data-path "$fixture/build-alias/DerivedData" --summary "$local_summary" >/dev/null 2>&1; then
		die "An ordinary build wrote through a signed output alias."
	fi
	[[ "$(<"$local_summary")" == original ]] || die "An early failure replaced a signed build summary."
	(signed_output_enter "$fixture/other")
	(
		unset VOIDDISPLAY_SIGNED_ROOT VOIDDISPLAY_SIGNED_TOKEN
		rc=0
		signed_output_enter "$root" || rc=$?
		[[ "$rc" == 75 ]] || die "Busy signing output did not return resource_busy."
	)
	verify_signed_runtime "$root" source "$expected"
	if (MISSING_CERT=yes verify_signed_runtime "$root" source "$expected") 2>/dev/null; then die "Missing certificate accepted"; fi
	if (verify_signed_runtime "$root" other "$expected") 2>/dev/null; then die "Stale source accepted"; fi
	cp "$summary" "$fixture/valid"
	for field in bundle_identifier team_identifier signing_authority app_path display_host_path; do
		jq --arg field "$field" '.[$field]="adhoc"' "$fixture/valid" >"$summary"
		if (verify_signed_runtime "$root" source "$(hash)") 2>/dev/null; then die "Invalid $field accepted"; fi
	done
	cp "$fixture/valid" "$summary"
	echo replacement >"$host"
	if (verify_signed_runtime "$root" source "$expected") 2>/dev/null; then die "Replaced host accepted"; fi
)
signed_output_enter "$root"
info "Signed identity and output ownership fixtures passed."
