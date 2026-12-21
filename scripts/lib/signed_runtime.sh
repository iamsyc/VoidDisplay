#!/usr/bin/env bash

# The summary is data. Both executable paths are constrained by the locked root.
verify_signed_runtime() {
	local root="$1" fingerprint="$2" expected_hash="$3"
	local summary="$root/signed-runtime-summary.json"
	local app="$root/xcode-build/DerivedData/Build/Products/Debug/VoidDisplay.app"
	local host="$app/Contents/MacOS/VoidDisplayHost" team authority metadata
	signed_output_validate "$root" || die "Signed output owner changed."
	[[ "$(shasum -a 256 <"$summary" | awk '{print $1}')" == "$expected_hash" ]] || die "Signed summary changed."
	team="${VOIDDISPLAY_DEVELOPMENT_TEAM_IDENTIFIER:-6HCGZ4HUVA}"
	authority="$(jq -er --arg team "$team" --arg app "$app" --arg host "$host" --arg source "$fingerprint" \
		--arg binary "$(shasum -a 256 <"$app/Contents/MacOS/VoidDisplay" | awk '{print $1}')" \
		--arg helper "$(shasum -a 256 <"$host" | awk '{print $1}')" '
        select(.status=="passed" and .team_identifier==$team and .bundle_identifier=="com.developerchen.voiddisplay.acceptance"
            and .source_fingerprint==$source and .app_path==$app and .display_host_path==$host
            and .app_sha256==$binary and .host_sha256==$helper and ($binary|length)==64 and ($helper|length)==64)
        | .signing_authority | select(startswith("Apple Development: "))' "$summary")" || die "Stale or mismatched signed runtime."
	verify_development_signed_app "$app" com.developerchen.voiddisplay.acceptance "$team" "$authority"
	codesign --verify --strict -R="$(development_requirement_expression "VoidDisplayHost" "$authority")" "$host" || die "Invalid host signature."
	metadata="$(codesign -dv --verbose=4 "$host" 2>&1)" || die "Host signature unavailable."
	grep -Fxq "TeamIdentifier=$team" <<<"$metadata" || die "Host team mismatch."
}
