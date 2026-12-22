#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"

require_command git jq node mktemp
mkdir -p "$AI_TMP_DIR"
fixture="$(mktemp -d "$AI_TMP_DIR/coverage-evidence.XXXXXX")"
fixture_alias="$fixture-alias"
trap 'rm -rf "$fixture"; rm -f "$fixture_alias"' EXIT
mkdir -p "$fixture/scripts/ci" "$fixture/scripts/lib" "$fixture/Sources/Example"
for helper in common artifacts checkpoint; do
	cp "$TOOL_ROOT/scripts/lib/$helper.sh" "$fixture/scripts/lib/$helper.sh"
done
cp "$TOOL_ROOT/scripts/lib/"{source_fingerprint,coverage_report}.mjs "$fixture/scripts/lib/"
printf '.ai-tmp/\n.build/\n' >"$fixture/.gitignore"
printf 'original\n' >"$fixture/Sources/Example/Example.swift"
cat >"$fixture/scripts/ci/unit.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$COVERAGE_FIXTURE_MODE" != "failed" ]] || exit 1
unit="${!#}"
mkdir -p "$unit"
jq -n --arg filename "$(cd "$ROOT_DIR" && pwd -P)/Sources/Example/Example.swift" \
  '{type:"llvm.coverage.json.export",data:[{files:[{filename:$filename,summary:{lines:{count:2,covered:1},functions:{count:1,covered:1},regions:{count:2,covered:1}},segments:[]}]}]}' \
  >"$unit/coverage.json"
input="$(node "$ROOT_DIR/scripts/lib/source_fingerprint.mjs" "$ROOT_DIR" unit)"
jq -n --arg fp "$input" --arg digest "$(shasum -a 256 <"$unit/coverage.json"|awk '{print $1}')" \
  '{run:"fixture",status:"passed",fingerprint:$fp,coverage_sha256:$digest}' >"$unit/unit-summary.json"
jq -n --arg fp "$input" '{run:"fixture",mode:"full",fingerprint:$fp,coverage:"YES",filters:[],errors:[]}' >"$unit/test-results.json"
if [[ "$COVERAGE_FIXTURE_MODE" == "drift" ]]; then
  printf 'edited during coverage\n' >"$ROOT_DIR/Sources/Example/Example.swift"
fi
STUB
chmod +x "$fixture/scripts/ci/unit.sh"
git -C "$fixture" init -q
git -C "$fixture" add .
git -C "$fixture" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
run_coverage() {
	local mode="$1"
	shift
	env -u TOOL_ROOT GITHUB_ACTIONS=false ROOT_DIR="${COVERAGE_FIXTURE_ROOT:-$fixture}" COVERAGE_FIXTURE_MODE="$mode" \
		GITHUB_STEP_SUMMARY="$fixture/.ai-tmp/output/step-summary.md" \
		"$TOOL_ROOT/scripts/ci/coverage.sh" --out-dir "$fixture/.ai-tmp/output" "$@"
}
# The first invocation must generate a report through the default aliased TOOL_ROOT.
ln -s "$fixture" "$fixture_alias"
for node_options in "" "--preserve-symlinks-main"; do
	rm -rf "$fixture/.ai-tmp/output"
	NODE_OPTIONS="$node_options" COVERAGE_FIXTURE_ROOT="$fixture_alias" run_coverage passed
	cmp "$fixture/.ai-tmp/output/coverage-report.md" "$fixture/.ai-tmp/output/step-summary.md"
	jq -e '.modules.Example.lines.percent == 50 and .files[0].path == "Sources/Example/Example.swift"' \
		"$fixture/.ai-tmp/output/coverage-report.json" >/dev/null || die "Coverage omitted sources under a symlinked repository root."
done
run_coverage passed
baseline="$fixture/.ai-tmp/test-evidence/coverage/all-targets/latest.json"
jq -e '.modules.Example.lines.percent == 50 and (.source_fingerprint | length > 0)' "$baseline" >/dev/null
# A failing unit stub proves report generation never starts a second suite.
unit="$fixture/.ai-tmp/output/unit"
run_coverage failed --from-unit "$unit"
jq -se --slurpfile picked "$unit/unit-summary.json" 'length==2 and all(.[]; .unit== ($picked[0]|{run,coverage_sha256}))' \
	"$fixture/.ai-tmp/output/coverage-summary.json" "$fixture/.ai-tmp/output/coverage-report.json" >/dev/null
(
	exec 8>>"$unit/.unit.lock"
	/usr/bin/lockf -s -t 0 8
	rc=0
	run_coverage failed --from-unit "$unit" || rc=$?
	[[ "$rc" == 75 ]] || die "Coverage read an active writer's output."
)
cp "$baseline" "$fixture/.ai-tmp/baseline-before.json"
for invalid in targeted stale altered; do
	case "$invalid" in
	targeted) field='.mode="targeted"' ;;
	stale) field='.mode="full" | .fingerprint="old"' ;;
	altered)
		field='.mode="full" | .fingerprint=$input'
		echo ' ' >>"$unit/coverage.json"
		;;
	esac
	jq --arg input "$(jq -r .fingerprint "$unit/unit-summary.json")" "$field" "$unit/test-results.json" >"$unit/changed"
	mv "$unit/changed" "$unit/test-results.json"
	if run_coverage failed --from-unit "$unit" >"$fixture/.ai-tmp/$invalid.log" 2>&1; then die "Accepted $invalid coverage."; fi
	cmp -s "$baseline" "$fixture/.ai-tmp/baseline-before.json" || die "Invalid report replaced the baseline."
done
for failure in failed drift; do
	if run_coverage "$failure" >"$fixture/.ai-tmp/$failure.log" 2>&1; then
		die "Coverage gate accepted $failure evidence."
	fi
	jq -e '.status == "failed"' "$fixture/.ai-tmp/output/coverage-summary.json" >/dev/null ||
		die "Coverage failure left a passing summary."
	cmp -s "$baseline" "$fixture/.ai-tmp/baseline-before.json" ||
		die "Coverage failure replaced the previous baseline."
done
# Two output directories still share one SwiftPM export in this checkout.
mkdir -p "$fixture/bin"
printf '%s\n' '#!/bin/bash' '[[ "$1" == --version ]] || exit 1' 'echo fixture' >"$fixture/bin/swift"
chmod +x "$fixture/bin/swift"
cp "$TOOL_ROOT/scripts/lib/parallel.sh" "$fixture/scripts/lib/"
printf 'select_required_xcode() { :; }\n' >"$fixture/scripts/lib/xcode.sh"
mkdir -p "$fixture/.ai-tmp/test-evidence/unit" "$fixture/.build/debug/codecov"
export_file="$fixture/.build/debug/codecov/default.profdata"
echo owned >"$export_file"
(
	exec 8>>"$fixture/.ai-tmp/test-evidence/unit/coverage.lock"
	/usr/bin/lockf -s -t 0 8
	if env PATH="$fixture/bin:$PATH" ROOT_DIR="$fixture" TOOL_ROOT="$fixture" "$TOOL_ROOT/scripts/ci/unit.sh" \
		--filter Sample --enable-code-coverage YES --out-dir "$fixture/.ai-tmp/competing" \
		>"$fixture/.ai-tmp/competing.log" 2>&1; then
		die "A competing writer acquired the SwiftPM coverage export."
	fi
	grep -q "Coverage export is in use" "$fixture/.ai-tmp/competing.log" || die "Missing coverage lock rejection."
	grep -qx owned "$export_file" || die "A competing writer could replace the active coverage export."
)
# A targeted run and a coverage run can also compete for the same explicit output.
(
	shared="$fixture/.ai-tmp/shared"
	mkdir -p "$shared"
	echo owned >"$shared/unit-summary.json"
	exec 8>>"$shared/.unit.lock"
	/usr/bin/lockf -s -t 0 8
	rc=0
	env PATH="$fixture/bin:$PATH" ROOT_DIR="$fixture" TOOL_ROOT="$fixture" "$TOOL_ROOT/scripts/ci/unit.sh" \
		--filter Sample --out-dir "$shared" >"$shared/contender.log" 2>&1 || rc=$?
	if [[ "$rc" != 75 ]] || ! grep -qx owned "$shared/unit-summary.json"; then
		die "Unit output lock did not protect the active run."
	fi
)
info "Coverage evidence lifecycle contract passed."
