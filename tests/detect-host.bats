#!/usr/bin/env bats
#
# parse_arguments lowercases --build/--clean/--arch before validating
# them. ${var,,} follows the locale, so under tr_TR an uppercase I
# became dotless ı and --build APPIMAGE was rejected as "appımage"
# (#997). The values are ASCII identifiers; lowercase them as ASCII.

setup() {
	TEST_TMP=$(mktemp -d)
	source "$BATS_TEST_DIRNAME/../scripts/_common.sh"
	source "$BATS_TEST_DIRNAME/../scripts/setup/detect-host.sh"
	# Globals parse_arguments reads (SC2034 can't see it use them)
	# shellcheck disable=SC2034
	distro_family='debian'
	# shellcheck disable=SC2034
	architecture='amd64'
	# build.sh's default; parse_arguments only validates it
	# shellcheck disable=SC2034
	cleanup_action='yes'
	cd "$TEST_TMP" || return 1
}

teardown() {
	rm -rf "$TEST_TMP"
}

require_tr_locale() {
	locale -a 2>/dev/null | grep -qixE 'tr_TR\.utf-?8' \
		|| skip 'tr_TR.UTF-8 locale not installed'
}

@test "parse_arguments: uppercase --build/--clean/--arch are lowercased" {
	run parse_arguments --build APPIMAGE --clean NO --arch ARM64
	[[ $status -eq 0 ]]
	[[ $output == *'Selected build format: appimage'* ]]
	[[ $output == *'Cleanup intermediate files: no'* ]]
	[[ $output == *'Target Architecture: arm64'* ]]
}

@test "parse_arguments: --build APPIMAGE accepted under tr_TR (#997)" {
	require_tr_locale
	export LC_ALL=tr_TR.UTF-8
	run parse_arguments --build APPIMAGE
	[[ $status -eq 0 ]]
	[[ $output == *'Selected build format: appimage'* ]]
}

@test "parse_arguments: --build NIX accepted under tr_TR (#997)" {
	require_tr_locale
	export LC_ALL=tr_TR.UTF-8
	run parse_arguments --build NIX
	[[ $status -eq 0 ]]
	[[ $output == *'Selected build format: nix'* ]]
}

@test "ci: the BATS job generates tr_TR.UTF-8 before the suite runs (#997)" {
	local wf="$BATS_TEST_DIRNAME/../.github/workflows/tests.yml"
	local gen suite
	gen=$(grep -n 'locale-gen tr_TR.UTF-8' "$wf" | head -1 | cut -d: -f1)
	suite=$(grep -n 'name: Run BATS test suite' "$wf" | cut -d: -f1)
	[[ -n $gen && -n $suite ]]
	((gen < suite))
}
