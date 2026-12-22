#!/usr/bin/env bash

if [[ -z "${VOIDDISPLAY_XCRESULT_SH_SOURCED:-}" ]]; then
	VOIDDISPLAY_XCRESULT_SH_SOURCED=1

	# shellcheck source=scripts/lib/common.sh
	source "$TOOL_ROOT/scripts/lib/common.sh"

	# Bind the complete result bundle to this run, including its test attachments.
	xcresult_digest() {
		[[ -d "$1" && ! -L "$1" ]] || return 1
		node - "$1" <<'NODE'
const {readdirSync, readFileSync} = require("node:fs");
const {createHash} = require("node:crypto");
const root = process.argv[2];
const hash = createHash("sha256");
let files = 0;
function visit(path) {
    for (const item of readdirSync(root+path,{withFileTypes:true}).sort((a,b)=>a.name < b.name ? -1 : 1)) {
        const relative = path+"/"+item.name;
        if (item.isDirectory()) visit(relative);
        else if (item.isFile()) {
            hash.update(relative+"\0").update(createHash("sha256").update(readFileSync(root+relative)).digest());
            ++files;
        } else process.exit(1);
    }
}
visit("");
if (!files) process.exit(1);
console.log(hash.digest("hex"));
NODE
	}

	xcresult_summary_json() {
		local xcresult_path="$1"
		[[ -d "$xcresult_path" ]] || die "Missing xcresult bundle: $xcresult_path"
		xcrun xcresulttool get test-results summary --path "$xcresult_path"
	}

	xcresult_test_evidence_json() {
		local xcresult_path="$1"
		shift
		local summary
		local tests
		local requested_selectors_json='[]'

		[[ -d "$xcresult_path" ]] || return 1
		summary="$(xcresult_summary_json "$xcresult_path" 2>/dev/null)" || return 1

		if [[ "$#" -eq 0 ]]; then set -- VoidDisplayUITests; fi
		requested_selectors_json="$(jq -cn --args '$ARGS.positional' -- "$@")" || return 1
		tests="$(xcrun xcresulttool get test-results tests --path "$xcresult_path" 2>/dev/null)" || return 1
		if [[ -n "${XCRESULT_TEST_TREE:-}" ]]; then
			printf '%s\n' "$tests" >"$XCRESULT_TEST_TREE" || return 1
		fi
		node "$TOOL_ROOT/scripts/lib/ui_test_report.mjs" --verify "$ROOT_DIR" "$(jq -er .totalTestCount <<<"$summary")" "$@" <<<"$tests" || return 1

		jq -ce \
			--argjson requested_selectors "$requested_selectors_json" \
			'(.totalTestCount // null) as $total
			| (.passedTests // null) as $passed
			| (.skippedTests // null) as $skipped
			| (.failedTests // null) as $failed
			| select([$total, $passed, $skipped, $failed] | all(.[]; type == "number"))
			| select(.result == "Passed" and $total > 0 and $passed == $total and $skipped == 0 and $failed == 0)
			| {result_status: .result, total_tests: $total, passed_tests: $passed, skipped_tests: $skipped, failed_tests: $failed, requested_selectors: $requested_selectors}' \
			<<<"$summary"
	}

	xcresult_test_evidence_valid() {
		xcresult_test_evidence_json "$@" >/dev/null
	}
fi
