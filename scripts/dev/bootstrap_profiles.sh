#!/usr/bin/env bash

if [[ -z "${VOIDDISPLAY_BOOTSTRAP_PROFILES_SH_SOURCED:-}" ]]; then
	VOIDDISPLAY_BOOTSTRAP_PROFILES_SH_SOURCED=1

	bootstrap_profile_exists() {
		case "$1" in
		full | static | unit | ui-smoke | xcode | release-smoke) return 0 ;;
		*) return 1 ;;
		esac
	}

	bootstrap_profile_commands() {
		case "$1" in
		full)
			printf '%s\n' actionlint shellcheck shfmt swiftformat swiftlint python3 timeout go jq node rg syft gh git xcrun xcodebuild swift bash zsh awk diff lipo codesign security tee
			;;
		static)
			printf '%s\n' actionlint shellcheck shfmt swiftformat swiftlint python3 timeout jq node rg git xcrun xcodebuild swift bash zsh awk diff grep sort wc tr mktemp
			;;
		unit)
			printf '%s\n' git go jq node python3 timeout rg xcrun xcodebuild swift awk
			;;
		ui-smoke)
			printf '%s\n' git go jq lockf mktemp node rg shasum xcodebuild grep xcrun awk tr tail tee
			;;
		xcode)
			printf '%s\n' git go jq node rg xcodebuild swift xcrun awk tr tail codesign security
			;;
		release-smoke)
			printf '%s\n' go jq node rg xcodebuild lipo codesign xcrun
			;;
		*)
			return 1
			;;
		esac
	}

	bootstrap_profile_mise_targets() {
		case "$1" in
		full)
			return 0
			;;
		static)
			printf '%s\n' \
				aqua:rhysd/actionlint \
				aqua:koalaman/shellcheck \
				aqua:mvdan/sh \
				swiftformat \
				aqua:realm/SwiftLint \
				aqua:jqlang/jq \
				node \
				aqua:BurntSushi/ripgrep
			;;
		unit)
			printf '%s\n' go node aqua:jqlang/jq aqua:BurntSushi/ripgrep
			;;
		ui-smoke | xcode | release-smoke)
			printf '%s\n' go node aqua:jqlang/jq aqua:BurntSushi/ripgrep
			;;
		*)
			return 1
			;;
		esac
	}
fi
