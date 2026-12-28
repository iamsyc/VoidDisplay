#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
# shellcheck source=scripts/lib/common.sh
source "$TOOL_ROOT/scripts/lib/common.sh"

cd "$ROOT_DIR"

require_command awk grep sort

profile_commands() {
	local profile="$1"

	"$TOOL_ROOT/scripts/dev/bootstrap.sh" --profile "$profile" --print-required-commands | sort -u
}

script_required_commands() {
	local script_path="$1"

	awk '
		/^[[:space:]]*require_command[[:space:]]/ {
			for (i = 2; i <= NF; i += 1) {
				value = $i
				gsub(/["'\'';]/, "", value)
				if (value != "" && value !~ /\$/) {
					print value
				}
			}
		}
	' "$script_path" | sort -u
}

doctor_required_commands() {
	local script_path="$1"

	awk '
		/^[[:space:]]*DOCTOR_REQUIRED_COMMANDS=\(/ { inside = 1 }
		inside { line = line " " $0 }
		inside && /\)/ {
			gsub(/.*DOCTOR_REQUIRED_COMMANDS=\(/, "", line)
			gsub(/\).*/, "", line)
			gsub(/["'\'';]/, "", line)
			split(line, values, /[[:space:]]+/)
			for (i in values) {
				if (values[i] != "") {
					print values[i]
				}
			}
			inside = 0
			line = ""
		}
	' "$script_path" | sort -u
}

script_command_contract() {
	local script_path="$1"

	{
		script_required_commands "$script_path"
		doctor_required_commands "$script_path"
	} | sort -u
}

assert_profile_covers_scripts() {
	local profile="$1"
	local profile_command_file="$WORK_DIR/$profile.commands"
	local script_path
	local command_name
	shift

	profile_commands "$profile" >"$profile_command_file"

	for script_path in "$@"; do
		while IFS= read -r command_name; do
			[[ -n "$command_name" ]] || continue
			if ! grep -Fx "$command_name" "$profile_command_file" >/dev/null; then
				die "$profile profile does not cover $command_name required by $script_path."
			fi
		done < <(script_command_contract "$script_path")
	done
}

WORK_DIR="${WORK_DIR:-$(make_artifact_dir bootstrap-profile-tests)}"
mkdir -p "$WORK_DIR"

assert_profile_covers_scripts static \
	scripts/ci/static_shell.sh \
	scripts/ci/static_workflows.sh \
	scripts/ci/static_project.sh \
	scripts/ci/test_bootstrap_profiles.sh \
	scripts/ci/test_classify.sh \
	scripts/ci/test_unit_filters.sh

assert_profile_covers_scripts unit scripts/ci/unit.sh
assert_profile_covers_scripts xcode scripts/dev/doctor.sh scripts/ci/xcode.sh
assert_profile_covers_scripts ui-smoke scripts/ci/ui_smoke.sh
assert_profile_covers_scripts release-smoke scripts/ci/release_smoke.sh

# Exercise CI preparation without installing anything or changing the host's
# default Xcode. Either failure must block publication of the cache identity.
prepare="$WORK_DIR/prepare"
mkdir -p "$prepare"/scripts/{lib,dev}
cp "$TOOL_ROOT/scripts/lib/"{common,parallel,xcode}.sh "$prepare/scripts/lib/"
cat >"$prepare/scripts/dev/bootstrap.sh" <<'STUB'
#!/bin/bash
[[ "$*" == "--profile unit" ]] || exit 1
echo tools >>"$GITHUB_PATH"
exit "$BOOTSTRAP_STATUS"
STUB
cat >"$prepare/xcodebuild" <<'STUB'
#!/bin/bash
printf 'Xcode 27.2\nBuild version %s\n' "$BUILD_NUMBER"
STUB
cat >"$prepare/swift" <<'STUB'
#!/bin/bash
echo "Apple Swift version $SWIFT_VERSION"
STUB
chmod +x "$prepare"/{scripts/dev/bootstrap.sh,xcodebuild,swift}

check_preparation() {
	local status=0
	: >"$prepare/env"
	: >"$prepare/out"
	: >"$prepare/path"
	env ROOT_DIR="$prepare" TOOL_ROOT="$prepare" AI_TMP_DIR="$prepare" PATH="$prepare:$PATH" DEVELOPER_DIR="$prepare" \
		GITHUB_ENV="$prepare/env" GITHUB_OUTPUT="$prepare/out" GITHUB_PATH="$prepare/path" \
		BOOTSTRAP_STATUS="$1" SWIFT_VERSION="$2" BUILD_NUMBER="$3" \
		"$TOOL_ROOT/scripts/ci/prepare_unit.sh" >"$prepare/run.log" 2>&1 || status=$?
	grep -Fxq tools "$prepare/path" || die "Missing unit bootstrap."
	if [[ "$4" == success ]]; then
		[[ "$status" == 0 && "$(<"$prepare/env")" == "DEVELOPER_DIR=$prepare" &&
		"$(<"$prepare/out")" == "xcode_cache_suffix=xcode-27.2-27B52" ]] || die "Wrong unit toolchain identity."
	else
		[[ "$status" != 0 && ! -s "$prepare/env" && ! -s "$prepare/out" ]] || die "Accepted invalid unit preparation."
	fi
}
check_preparation 0 6.4.2 27B52 success
check_preparation 8 6.4.2 27B52 failure
check_preparation 0 6.3 27B52 failure
check_preparation 0 6.4.2 "" failure

info "Bootstrap profile fixtures passed."
