#!/usr/bin/env bash

if [[ -z "${VOIDDISPLAY_CHECKPOINT_SH_SOURCED:-}" ]]; then
	VOIDDISPLAY_CHECKPOINT_SH_SOURCED=1

	# shellcheck source=scripts/lib/common.sh
	source "$TOOL_ROOT/scripts/lib/common.sh"

	source_tree_fingerprint() {
		node "$TOOL_ROOT/scripts/lib/source_fingerprint.mjs" "$ROOT_DIR" "${1:-all}"
	}

	checkpoint_run_fingerprint() {
		printf '%s\0' "$@" | shasum -a 256 | awk '{print $1}'
	}

	# Live outside the selectable output directory. A rerun or --restart cannot
	# replace the first unresolved observation for identical inputs.
	checkpoint_ui_key() {
		checkpoint_run_fingerprint "$1" "$2" "$(sw_vers -productVersion)-$(sw_vers -buildVersion)" "$3" Debug
	}

	checkpoint_ui_unresolved() {
		[[ -d "$1" ]] && ! node "$TOOL_ROOT/scripts/lib/ui_test_report.mjs" --check-failures "$1" "$2"
	}

	checkpoint_record_failure() {
		local root="$ROOT_DIR/.ai-tmp/test-evidence/failures"
		mkdir -p "$root"
		(
			set -C
			printf '%s\n' "$2" >"$root/$1"
		) 2>/dev/null || [[ -s "$root/$1" ]]
	}

	checkpoint_has_failure() {
		local path="$ROOT_DIR/.ai-tmp/test-evidence/failures/$1"
		[[ -f "$path" ]] || return 1
		warn "Unresolved first failure: $(<"$path")"
	}

	# Match executed identities rather than the spelling or order of the filters.
	checkpoint_unit_unresolved() {
		local overlap
		overlap="$(node "$TOOL_ROOT/scripts/lib/test_results.mjs" --overlap "$ROOT_DIR/.ai-tmp/test-evidence" "$@")" || return 0
		[[ -n "$overlap" ]] || return 1
		warn "Unresolved unit failure: $overlap"
	}

	checkpoint_evidence_digest() {
		local key="$1" file
		shift
		for file in "$@"; do [[ -s "$file" ]] || return 1; done
		local digests
		digests="$(shasum -a 256 "$@")" || return 1
		checkpoint_run_fingerprint "$key" "$digests"
	}

	checkpoint_stage_passed() {
		local checkpoint_path="$1"
		local stage="$2"
		local stage_fingerprint="$3"

		[[ -f "$checkpoint_path" ]] || return 1
		jq -e \
			--arg stage "$stage" \
			--arg stage_fingerprint "$stage_fingerprint" \
			'.stages[$stage].status == "passed" and .stages[$stage].fingerprint == $stage_fingerprint' \
			"$checkpoint_path" >/dev/null
	}

	checkpoint_stage_duration() {
		local checkpoint_path="$1"
		local stage="$2"

		jq -r --arg stage "$stage" '.stages[$stage].duration_seconds // 0' "$checkpoint_path"
	}

	checkpoint_invalidate_stage() {
		local checkpoint_path="$1"
		local stage="$2"
		local temporary_path

		[[ -f "$checkpoint_path" ]] || return 0
		if ! jq -e 'type == "object"' "$checkpoint_path" >/dev/null 2>&1; then
			rm -f -- "$checkpoint_path"
			return 0
		fi

		temporary_path="$(mktemp "$(dirname "$checkpoint_path")/.$(basename "$checkpoint_path").XXXXXX")"
		if ! jq \
			--arg stage "$stage" \
			--arg invalidated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
			'.updated_at = $invalidated_at
			| .stages = (.stages // {})
			| del(.stages[$stage])' \
			"$checkpoint_path" >"$temporary_path"; then
			rm -f -- "$temporary_path"
			return 1
		fi
		mv -f "$temporary_path" "$checkpoint_path"
	}

	checkpoint_mark_stage_passed() {
		local checkpoint_path="$1"
		local stage="$2"
		local stage_fingerprint="$3"
		local source_fingerprint="$4"
		local duration_seconds="$5"
		local existing='{}'
		local temporary_path

		if [[ -f "$checkpoint_path" ]] && jq -e 'type == "object"' "$checkpoint_path" >/dev/null 2>&1; then
			existing="$(<"$checkpoint_path")"
		fi

		mkdir -p "$(dirname "$checkpoint_path")"
		temporary_path="$(mktemp "$(dirname "$checkpoint_path")/.$(basename "$checkpoint_path").XXXXXX")"
		jq \
			--arg source_fingerprint "$source_fingerprint" \
			--arg stage "$stage" \
			--arg stage_fingerprint "$stage_fingerprint" \
			--arg completed_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
			--argjson duration_seconds "$duration_seconds" \
			'.source_fingerprint = $source_fingerprint
			| .updated_at = $completed_at
			| .stages = (.stages // {})
			| .stages[$stage] = {status: "passed", fingerprint: $stage_fingerprint, completed_at: $completed_at, duration_seconds: $duration_seconds}' \
			<<<"$existing" >"$temporary_path"
		mv -f "$temporary_path" "$checkpoint_path"
	}

	require_source_tree_unchanged() {
		local expected_fingerprint="$1"
		local context="$2"
		local actual_fingerprint

		actual_fingerprint="$(source_tree_fingerprint "${3:-all}")"
		[[ "$actual_fingerprint" == "$expected_fingerprint" ]] ||
			die "Repository source changed during $context. Discard this mixed-source result and rerun the gate."
	}
fi
