#!/usr/bin/env bash

if [[ -z "${VOIDDISPLAY_XCODE_SH_SOURCED:-}" ]]; then
	VOIDDISPLAY_XCODE_SH_SOURCED=1

	# shellcheck source=scripts/lib/common.sh
	source "$TOOL_ROOT/scripts/lib/common.sh"

	require_xcode_build_environment() {
		[[ -z "${XCODE_XCCONFIG_FILE:-}" ]] ||
			die "XCODE_XCCONFIG_FILE is not supported by repository builds. Unset it before running validation."
	}

	# Only standalone, unsigned Debug builds own a local incremental directory.
	# CI and callers supplying their own output paths retain their build contract.
	xcode_local_cache_path() {
		local action="$1" configuration="$2" signing="$3" output="$4" derived="$5"
		[[ "$action" == build && "$configuration" == Debug && "$signing" == disabled ]] || return 0
		[[ -z "$output" && -z "$derived" && "${CI:-false}" == false && "${GITHUB_ACTIONS:-false}" == false ]] || return 0
		[[ -e "$ROOT_DIR/.git" ]] || return 0
		local common
		common="$(git -C "$ROOT_DIR" rev-parse --path-format=absolute --git-common-dir)" || return 1
		printf '%s/.ai-tmp/xcode-cache\n' "${common%/.git}"
	}

	# Concurrent Swift jobs can emit different path-bearing outputs for the
	# same CAS key. Clone a finished generation (copy-on-write on APFS) and
	# lock only the snapshot operations, never the compilation.
	xcode_cache_checkout() (
		local root="$1" session="$2"
		exec 6>>"$root/snapshot.lock"
		/usr/bin/lockf 6
		if [[ -d "$root/current" ]]; then
			stat -f %i "$root/current" >"$session/base"
			/bin/cp -cR "$root/current" "$session/CompilationCache.noindex"
		fi
	)

	xcode_cache_publish() (
		local root="$1" session="$2"
		exec 6>>"$root/snapshot.lock"
		/usr/bin/lockf 6
		# A sibling already published from this generation. Keep its results.
		if [[ -d "$root/current" ]]; then
			[[ -f "$session/base" && "$(<"$session/base")" == "$(stat -f %i "$root/current")" ]] || return 0
			mv "$root/current" "$session/previous"
		fi
		mv "$session/CompilationCache.noindex" "$root/current"
	)

	select_required_xcode() {
		local expected_xcode_prefix="${EXPECTED_XCODE_VERSION_PREFIX:-27.2}"
		local expected_swift_prefix="${EXPECTED_SWIFT_VERSION_PREFIX:-6.4}"
		local candidates=()
		local candidate

		if [[ -n "${DEVELOPER_DIR:-}" ]]; then
			candidates+=("$DEVELOPER_DIR")
		fi
		candidates+=(
			"/Applications/Xcode-27.2.0.app/Contents/Developer"
			"/Applications/Xcode_27.2.app/Contents/Developer"
			"/Applications/Xcode_27.2.0.app/Contents/Developer"
			"/Applications/Xcode.app/Contents/Developer"
		)

		for candidate in "${candidates[@]}"; do
			[[ -d "$candidate" ]] || continue

			local xcode_version swift_version
			# Keep the exact identities used to select this process's toolchain.
			SELECTED_XCODE_IDENTITY="$(DEVELOPER_DIR="$candidate" xcodebuild -version)" || continue
			# Ask the selected compiler for the same version and target directly.
			SELECTED_SWIFT_IDENTITY="$(DEVELOPER_DIR="$candidate" swift -frontend -version 2>/dev/null)" || continue
			xcode_version="$(awk 'NR==1{print $2}' <<<"$SELECTED_XCODE_IDENTITY")"
			swift_version="$(awk 'match($0, /Swift version [0-9.]+/) { print substr($0, RSTART + 14, RLENGTH - 14); exit }' <<<"$SELECTED_SWIFT_IDENTITY")"

			if [[ "$xcode_version" == "$expected_xcode_prefix"* && "$swift_version" == "$expected_swift_prefix"* ]]; then
				export DEVELOPER_DIR="$candidate"
				info "Selected Xcode $xcode_version at $candidate"
				info "Swift version $swift_version"
				return 0
			fi

			warn "Rejected Xcode at $candidate: Xcode=$xcode_version Swift=$swift_version"
		done

		warn "Required Xcode $expected_xcode_prefix with Swift $expected_swift_prefix was not found."
		return 1
	}

	xcode_test_products_manifest_path() {
		local derived_data_path="$1"
		printf '%s/Build/Products/voiddisplay-test-products.json\n' "$derived_data_path"
	}

	xcode_products_metadata() {
		local products="$1/Build/Products" configuration="$2" binary digests
		local plist="$products/$configuration/VoidDisplay.app/Contents/Info.plist"
		[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist")" == com.developerchen.voiddisplay.ui-app ]] || return 1
		local files=("$plist")
		for binary in \
			"VoidDisplay.app/Contents/MacOS/VoidDisplay" \
			"VoidDisplay.app/Contents/MacOS/VoidDisplayHost" \
			"VoidDisplay.app/Contents/Resources/voiddisplay-relay" \
			"VoidDisplayUITests-Runner.app/Contents/MacOS/VoidDisplayUITests-Runner" \
			"VoidDisplayUITests-Runner.app/Contents/PlugIns/VoidDisplayUITests.xctest/Contents/MacOS/VoidDisplayUITests"; do
			[[ -s "$products/$configuration/$binary" && -x "$products/$configuration/$binary" ]] || return 1
			files+=("$products/$configuration/$binary")
		done
		# In Debug, Xcode can put the actual app code behind a small launcher.
		local dylib="$products/$configuration/VoidDisplay.app/Contents/MacOS/VoidDisplay.debug.dylib"
		if [[ -f "$dylib" ]]; then
			files+=("$dylib")
		fi
		local run_file
		run_file="$(find "$products" -type f -name '*.xctestrun' -print)" || return 1
		[[ -f "$run_file" && -s "$run_file" ]] || return 1
		digests="$(/sbin/sha256 -q "${files[@]}" "$run_file")" || return 1
		jq -cnR --arg configuration "$2" --arg destination "$3" --arg source_fingerprint "$4" \
			--arg xcode_identity "$5" --arg root_dir "$6" --arg project "$7" --arg scheme "$8" \
			'{version:3, configuration:$configuration, destination:$destination, source_fingerprint:$source_fingerprint,
					xcode_identity:$xcode_identity, root_dir:$root_dir, project:$project, scheme:$scheme, sha256:[inputs]}' <<<"$digests"
	}

	write_xcode_test_products() {
		local metadata
		metadata="$(xcode_products_metadata "$@")" || return 1
		write_json_file "$(xcode_test_products_manifest_path "$1")" --argjson metadata "$metadata" '$metadata'
	}

	xcode_test_products_exist() {
		local manifest metadata
		manifest="$(xcode_test_products_manifest_path "$1")"
		[[ -s "$manifest" ]] || return 1
		metadata="$(xcode_products_metadata "$@")" || return 1
		jq -es --argjson metadata "$metadata" '. == [$metadata]' "$manifest" >/dev/null
	}

	require_xcode_test_products() {
		local derived_data_path="$1"

		xcode_test_products_exist "$@" ||
			die "Xcode test products are incomplete. Run build-for-testing first: $derived_data_path"
	}

	canonical_existing_path() {
		local path="$1"
		[[ -e "$path" ]] || die "Path does not exist: $path"
		if [[ -d "$path" ]]; then
			(cd "$path" && pwd -P)
			return
		fi
		local parent
		parent="$(cd "${path%/*}" && pwd -P)"
		printf '%s/%s\n' "$parent" "${path##*/}"
	}

	validate_development_project_path() {
		local project_path="$1"
		local expected_project_path="$2"
		local canonical_project_path
		local canonical_expected_project_path

		canonical_project_path="$(canonical_existing_path "$project_path")"
		canonical_expected_project_path="$(canonical_existing_path "$expected_project_path")"
		[[ "$canonical_project_path" == "$canonical_expected_project_path" ]] ||
			die "Development signing is limited to the repository VoidDisplay project: $canonical_expected_project_path"
	}

	development_requirement_expression() {
		local expected_identifier="$1"
		local expected_authority="$2"
		printf 'identifier "%s" and anchor apple generic and certificate leaf[subject.CN] = "%s" and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */\n' \
			"$expected_identifier" \
			"$expected_authority"
	}

	development_signing_authority() {
		local app_path="$1"
		local metadata
		local authority

		metadata="$(codesign -dv --verbose=4 "$app_path" 2>&1)"
		authority="$(
			awk '
				/^Authority=Apple Development:/ {
					sub(/^Authority=/, "")
					print
					exit
				}
			' <<<"$metadata"
		)"
		[[ "$authority" == "Apple Development: "* ]] ||
			die "Development-signed app does not use an Apple Development certificate."
		printf '%s\n' "$authority"
	}

	validate_development_signature_evidence() {
		local metadata="$1"
		local designated_requirement="$2"
		local expected_identifier="$3"
		local expected_team_identifier="$4"
		local expected_authority="$5"
		local actual_identifier
		local actual_team_identifier
		local authority
		local actual_designated_requirement
		local expected_designated_requirement

		actual_identifier="$(awk -F= '$1 == "Identifier" { print $2; exit }' <<<"$metadata")"
		actual_team_identifier="$(awk -F= '$1 == "TeamIdentifier" { print $2; exit }' <<<"$metadata")"
		authority="$(
			awk '
				/^Authority=Apple Development:/ {
					sub(/^Authority=/, "")
					print
					exit
				}
			' <<<"$metadata"
		)"

		[[ "$actual_identifier" == "$expected_identifier" ]] ||
			die "Development-signed app identifier mismatch: expected=$expected_identifier actual=${actual_identifier:-missing}"
		[[ "$actual_team_identifier" == "$expected_team_identifier" ]] ||
			die "Development-signed app team mismatch: expected=$expected_team_identifier actual=${actual_team_identifier:-missing}"
		[[ "$expected_authority" == "Apple Development: "* ]] ||
			die "Expected signing authority is not an Apple Development certificate: $expected_authority"
		[[ "$authority" == "$expected_authority" ]] ||
			die "Development-signed app authority mismatch: expected=$expected_authority actual=${authority:-missing}"
		! rg -q '(^Signature=adhoc$|CodeDirectory .*\badhoc\b|^TeamIdentifier=not set$)' <<<"$metadata" ||
			die "Development-signed app resolved to an ad hoc signature."
		rg -q '^CodeDirectory .*flags=.*\([^)]*\bruntime\b[^)]*\)' <<<"$metadata" ||
			die "Development-signed app does not enable Hardened Runtime."
		rg -q '^Info\.plist entries=[1-9][0-9]*$' <<<"$metadata" ||
			die "Development-signed app does not bind its Info.plist."
		rg -q '^Sealed Resources version=' <<<"$metadata" ||
			die "Development-signed app does not seal its resources."
		actual_designated_requirement="$(awk '/^designated => / { print; exit }' <<<"$designated_requirement")"
		expected_designated_requirement="designated => $(development_requirement_expression "$expected_identifier" "$expected_authority")"
		[[ "$actual_designated_requirement" == "$expected_designated_requirement" ]] ||
			die "Development-signed app designated requirement differs from the expected canonical requirement."
	}

	verify_development_signed_app() {
		local app_path="$1"
		local expected_identifier="$2"
		local expected_team_identifier="$3"
		local expected_authority="$4"
		local info_plist="$app_path/Contents/Info.plist"
		local bundle_identifier
		local metadata
		local designated_requirement
		local requirement_expression

		[[ -d "$app_path" ]] || die "Development-signed app is missing: $app_path"
		[[ -f "$info_plist" ]] || die "Development-signed app Info.plist is missing: $info_plist"

		bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist")"
		[[ "$bundle_identifier" == "$expected_identifier" ]] ||
			die "Development-signed app bundle identifier mismatch: expected=$expected_identifier actual=$bundle_identifier"

		codesign --verify --deep --strict --verbose=2 "$app_path" ||
			die "Development-signed app failed strict code-signature verification."
		requirement_expression="$(development_requirement_expression "$expected_identifier" "$expected_authority")"
		codesign --verify --deep --strict --verbose=2 -R="$requirement_expression" "$app_path" ||
			die "Development-signed app failed the expected code requirement."
		metadata="$(codesign -dv --verbose=4 "$app_path" 2>&1)"
		designated_requirement="$(codesign -dr - "$app_path" 2>&1)"
		validate_development_signature_evidence \
			"$metadata" \
			"$designated_requirement" \
			"$expected_identifier" \
			"$expected_team_identifier" \
			"$expected_authority"

		info "Verified Apple Development signature: $expected_authority"
		info "Verified signed app: $app_path"
	}
fi
