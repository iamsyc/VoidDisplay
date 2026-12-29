#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/artifacts.sh
source "$TOOL_ROOT/scripts/lib/artifacts.sh"
# shellcheck source=scripts/lib/xcode.sh
source "$TOOL_ROOT/scripts/lib/xcode.sh"
# shellcheck source=scripts/lib/xcresult.sh
source "$TOOL_ROOT/scripts/lib/xcresult.sh"

require_command git jq mktemp
mkdir -p "$AI_TMP_DIR"
fixture_root="$(mktemp -d "$AI_TMP_DIR/reuse-evidence.XXXXXX")"
trap 'rm -rf "$fixture_root"' EXIT

(
	unset CI GITHUB_ACTIONS
	ROOT_DIR="$fixture_root/main/VoidDisplay"
	linked="$fixture_root/agent/VoidDisplay"
	git init --quiet "$ROOT_DIR"
	git -C "$ROOT_DIR" worktree add --quiet --orphan -b fixture "$linked"
	cache="$(xcode_local_cache_path build Debug disabled "" "")"
	[[ "$cache" == "$(cd "$ROOT_DIR" && pwd -P)/.ai-tmp/xcode-cache" ]] ||
		die "Local Debug cache is not owned by the primary worktree."
	ROOT_DIR="$linked"
	[[ "$(xcode_local_cache_path build Debug disabled "" "")" == "$cache" ]] ||
		die "Linked worktrees did not share the compilation cache."
	[[ -z "$(CI=true xcode_local_cache_path build Debug disabled "" "")" &&
	-z "$(CI=1 xcode_local_cache_path build Debug disabled "" "")" &&
	-z "$(GITHUB_ACTIONS=true xcode_local_cache_path build Debug disabled "" "")" &&
	-z "$(xcode_local_cache_path build Release disabled "" "")" &&
	-z "$(xcode_local_cache_path build Debug development "" "")" &&
	-z "$(xcode_local_cache_path build-for-testing Debug disabled "" "")" &&
	-z "$(xcode_local_cache_path build Debug disabled output "")" &&
	-z "$(xcode_local_cache_path build Debug disabled "" derived)" ]] ||
		die "A non-default build selected the local Debug cache."

	mkdir -p "$cache/current" "$cache/first" "$cache/second"
	echo seed >"$cache/current/value"
	xcode_cache_checkout "$cache" "$cache/first"
	xcode_cache_checkout "$cache" "$cache/second"
	echo updated >"$cache/first/CompilationCache.noindex/value"
	[[ "$(<"$cache/second/CompilationCache.noindex/value")" == seed && "$(<"$cache/current/value")" == seed ]] ||
		die "A concurrent compiler modified another build's snapshot."
	xcode_cache_publish "$cache" "$cache/first"
	xcode_cache_publish "$cache" "$cache/second"
	[[ "$(<"$cache/current/value")" == updated ]] || die "A stale build replaced the newer cache."
)

derived_data="$fixture_root/DerivedData"
products_path="$derived_data/Build/Products"
mkdir -p "$products_path"
xctestrun_path="$products_path/VoidDisplay_macosx-arm64.xctestrun"
manifest_path="$(xcode_test_products_manifest_path "$derived_data")"
source_fingerprint="fixture-source"
xcode_identity="xcode-27.2-fixture"
root_dir="$fixture_root/source"
project="VoidDisplay.xcodeproj"
scheme="VoidDisplay"
configuration="Debug"
destination="platform=macOS,arch=arm64"
product_binaries=(
	"VoidDisplay.app/Contents/MacOS/VoidDisplay"
	"VoidDisplay.app/Contents/MacOS/VoidDisplayHost"
	"VoidDisplay.app/Contents/Resources/voiddisplay-relay"
	"VoidDisplayUITests-Runner.app/Contents/MacOS/VoidDisplayUITests-Runner"
	"VoidDisplayUITests-Runner.app/Contents/PlugIns/VoidDisplayUITests.xctest/Contents/MacOS/VoidDisplayUITests"
)
for binary in "${product_binaries[@]}"; do
	mkdir -p "$products_path/$configuration/${binary%/*}"
	printf 'fixture executable\n' >"$products_path/$configuration/$binary"
	chmod +x "$products_path/$configuration/$binary"
done
mkdir -p "$root_dir"
plist="$products_path/$configuration/VoidDisplay.app/Contents/Info.plist"
echo '{"CFBundleIdentifier":"com.developerchen.voiddisplay.ui-app"}' >"$plist"
printf 'fixture xctestrun\n' >"$xctestrun_path"
products_args=(
	"$derived_data"
	"$configuration"
	"$destination"
	"$source_fingerprint"
	"$xcode_identity"
	"$root_dir"
	"$project"
	"$scheme"
)
write_xcode_test_products "${products_args[@]}"
xcode_test_products_exist "${products_args[@]}" ||
	die "Xcode product probe rejected matching build provenance."
cp "$plist" "$fixture_root/original.plist"
echo '{"CFBundleIdentifier":"com.developerchen.voiddisplay"}' >"$plist"
if xcode_test_products_exist "${products_args[@]}" || write_xcode_test_products "${products_args[@]}"; then
	die "A daily app was accepted as the UI test target."
fi
mv "$fixture_root/original.plist" "$plist"
cp "$xctestrun_path" "$products_path/extra.xctestrun"
if xcode_test_products_exist "${products_args[@]}"; then die "Ambiguous xctestrun file was accepted."; fi
rm "$products_path/extra.xctestrun"
for binary in "${product_binaries[@]}"; do
	mv "$products_path/$configuration/$binary" "$fixture_root/saved-binary"
	if xcode_test_products_exist "${products_args[@]}"; then
		die "Xcode product probe accepted a missing executable: $binary"
	fi
	printf 'different bytes\n' >"$products_path/$configuration/$binary"
	chmod +x "$products_path/$configuration/$binary"
	if xcode_test_products_exist "${products_args[@]}"; then die "Replaced executable was accepted: $binary"; fi
	mv "$fixture_root/saved-binary" "$products_path/$configuration/$binary"
done
if xcode_test_products_exist \
	"$derived_data" Release "$destination" "$source_fingerprint" "$xcode_identity" "$root_dir" "$project" "$scheme"; then
	die "Xcode product probe accepted the wrong configuration."
fi
if xcode_test_products_exist \
	"$derived_data" "$configuration" "$destination" changed-source "$xcode_identity" "$root_dir" "$project" "$scheme"; then
	die "Xcode product probe accepted products from different source."
fi

rm -f "$manifest_path"
if (require_xcode_test_products "${products_args[@]}") >/dev/null 2>&1; then
	die "Required Xcode product check accepted missing provenance."
fi

fixture_bin="$fixture_root/bin"
result_bundle="$fixture_root/Result.xcresult"
mkdir -p "$fixture_bin" "$result_bundle"
printf '%s\n' \
	'#!/usr/bin/env bash' \
	'[[ "${XCRESULT_FIXTURE_MODE:-valid}" != "broken" ]] || exit 2' \
	'case " $* " in' \
	'*" get test-results summary "*) exec /bin/cat "$XCRESULT_FIXTURE_ROOT/${XCRESULT_FIXTURE_MODE:-valid}.json" ;;' \
	'*" get test-results tests "*) exec /bin/cat "$XCRESULT_FIXTURE_ROOT/tests.json" ;;' \
	'*) exit 2 ;;' \
	'esac' \
	>"$fixture_bin/xcrun"
chmod +x "$fixture_bin/xcrun"

jq -n '{result: "Passed", totalTestCount: 3, passedTests: 3, skippedTests: 0, failedTests: 0}' >"$fixture_root/valid.json"
jq -n '{result: "Passed", totalTestCount: 0, passedTests: 0, skippedTests: 0, failedTests: 0}' >"$fixture_root/zero.json"
jq -n '{result: "Failed", totalTestCount: 3, passedTests: 2, skippedTests: 0, failedTests: 1}' >"$fixture_root/failed.json"
jq -n '{result: "Passed", totalTestCount: 3, passedTests: 0, skippedTests: 3, failedTests: 0}' >"$fixture_root/all-skipped.json"
ROOT_DIR="$fixture_root/source"
mkdir -p "$ROOT_DIR/UITests/VoidDisplayUITests"
cat >"$ROOT_DIR/UITests/VoidDisplayUITests/Home.swift" <<'SWIFT'
final class HomeSmokeTests: XCTestCase {
    func testHomeCoreJourney() {}
    func testSecond() {}
    func testThird() {}
}
SWIFT
jq -n '{testNodes:[("testHomeCoreJourney","testSecond","testThird") | {nodeType:"Test Case",result:"Passed",nodeIdentifierURL:("test://com.apple.xcode/VoidDisplay/VoidDisplayUITests/HomeSmokeTests/"+.)}]}' >"$fixture_root/tests.json"

valid_evidence="$(
	PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" XCRESULT_FIXTURE_MODE=valid \
		xcresult_test_evidence_json \
		"$result_bundle" \
		"VoidDisplayUITests" \
		"VoidDisplayUITests/HomeSmokeTests" \
		"VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney"
)" ||
	die "xcresult evidence probe rejected a passing result."
jq -e \
	'.result_status == "Passed"
	and .total_tests == 3
	and .passed_tests == 3
	and .skipped_tests == 0
	and .failed_tests == 0
	and .requested_selectors == [
		"VoidDisplayUITests",
		"VoidDisplayUITests/HomeSmokeTests",
		"VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney"
	]' \
	<<<"$valid_evidence" >/dev/null ||
	die "xcresult evidence probe returned unexpected normalized evidence."
if PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" XCRESULT_FIXTURE_MODE=zero \
	xcresult_test_evidence_valid "$result_bundle"; then
	die "xcresult evidence probe accepted zero tests."
fi
if PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" XCRESULT_FIXTURE_MODE=failed \
	xcresult_test_evidence_valid "$result_bundle"; then
	die "xcresult evidence probe accepted failed tests."
fi
if PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" XCRESULT_FIXTURE_MODE=all-skipped \
	xcresult_test_evidence_valid "$result_bundle"; then
	die "xcresult evidence probe accepted an all-skipped test run."
fi
if PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" XCRESULT_FIXTURE_MODE=broken \
	xcresult_test_evidence_valid "$result_bundle"; then
	die "xcresult evidence probe accepted unreadable test results."
fi
if PATH="$fixture_bin:$PATH" XCRESULT_FIXTURE_ROOT="$fixture_root" \
	xcresult_test_evidence_valid \
	"$result_bundle" \
	"VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney" \
	"VoidDisplayUITests/HomeSmokeTests/testSelectorThatDoesNotExist"; then
	die "xcresult selector probe accepted one valid selector plus one missing selector."
fi

info "Reusable Xcode evidence contract passed."
