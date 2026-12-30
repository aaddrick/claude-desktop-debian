#!/usr/bin/env bats
#
# launcher-file-modes.bats
# The launcher's own files stay private whatever the umask
# (GHSA-gjfj-hprp-x5qm). launcher.log holds Electron's raw output, and
# config-backups/ holds copies of claude_desktop_config.json, whose MCP
# env blocks often carry API keys. Under the common umask 022 they used
# to land 0644 in 0755 folders, readable by every local user who can
# enter the home folder, and the backups kept that mode for five
# rotations after the app tightened the source.
#
#   ~/.cache/claude-desktop-debian      0700
#   .../launcher.log, launcher.log.N    0600
#   .../config-backups                  0700
#   .../config-backups/*                0600
#
# An existing install's looser modes are tightened on the next launch.
# No global umask is set: the shell's umask must be the same afterwards,
# or the app and MCP servers would create their files differently.

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"

setup() {
	TEST_TMP=$(mktemp -d)
	export HOME="$TEST_TMP/home"
	export XDG_CACHE_HOME="$TEST_TMP/cache"
	export XDG_CONFIG_HOME="$TEST_TMP/config"
	mkdir -p "$HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME/Claude"
	CFG="$XDG_CONFIG_HOME/Claude/claude_desktop_config.json"
	LOGDIR="$XDG_CACHE_HOME/claude-desktop-debian"
	BACKUPS="$LOGDIR/config-backups"
	umask 022
	# shellcheck source=scripts/launcher-common.sh
	source "$SCRIPT_DIR/../scripts/launcher-common.sh"
}

teardown() {
	rm -rf "$TEST_TMP"
}

mode() {
	stat -c '%a' "$1"
}

@test "setup_logging: a new log folder is 0700, and logs nothing on its own" {
	setup_logging
	[[ $(mode "$LOGDIR") == 700 ]]
	# A launch that logs nothing leaves no log (the reaper tests rely
	# on that); the first write creates it.
	[[ ! -e $log_file ]]
}

@test "log_message: the first write creates the log 0600 under umask 022" {
	setup_logging
	log_message 'hello'
	[[ $(mode "$log_file") == 600 ]]
	log_message 'again'
	[[ $(mode "$log_file") == 600 ]]
	[[ $(wc -l < "$log_file") -eq 2 ]]
}

@test "run_electron_and_cleanup: Electron's output creates the log 0600" {
	setup_logging
	run_electron_and_cleanup bash -c 'echo electron-says-hi'
	[[ $(mode "$log_file") == 600 ]]
	grep -q electron-says-hi "$log_file"
}

@test "setup_logging: an existing install's loose modes are tightened" {
	mkdir -p "$LOGDIR"
	chmod 755 "$LOGDIR"
	echo old > "$LOGDIR/launcher.log"
	echo older > "$LOGDIR/launcher.log.1"
	chmod 644 "$LOGDIR/launcher.log" "$LOGDIR/launcher.log.1"

	setup_logging
	[[ $(mode "$LOGDIR") == 700 ]]
	[[ $(mode "$LOGDIR/launcher.log") == 600 ]]
	[[ $(mode "$LOGDIR/launcher.log.1") == 600 ]]
	# Tightened in place, not replaced.
	grep -qx old "$LOGDIR/launcher.log"
}

@test "setup_logging: a log rotated on this launch is 0600 too" {
	mkdir -p "$LOGDIR"
	head -c $((5 * 1024 * 1024 + 1)) /dev/zero > "$LOGDIR/launcher.log"
	chmod 644 "$LOGDIR/launcher.log"

	setup_logging
	[[ -f $LOGDIR/launcher.log.1 ]]
	[[ $(mode "$LOGDIR/launcher.log.1") == 600 ]]
	log_message 'first line after rotation'
	[[ $(mode "$LOGDIR/launcher.log") == 600 ]]
}

@test "setup_logging: a symlinked log is not followed into a chmod" {
	mkdir -p "$LOGDIR"
	local target="$TEST_TMP/elsewhere"
	echo x > "$target"
	chmod 644 "$target"
	ln -s "$target" "$LOGDIR/launcher.log"

	setup_logging
	[[ $(mode "$target") == 644 ]]
}

@test "setup_logging: the shell's umask is left as it was" {
	setup_logging
	[[ $(umask) == 0022 ]]
}

@test "backup_user_config: the folder is 0700 and a copy of a 0644 config 0600" {
	echo '{"mcpServers":{"x":{"env":{"API_KEY":"k"}}}}' > "$CFG"
	chmod 644 "$CFG"

	backup_user_config
	[[ $(mode "$BACKUPS") == 700 ]]
	[[ $(mode "$BACKUPS/claude_desktop_config.json.1") == 600 ]]
	cmp -s "$CFG" "$BACKUPS/claude_desktop_config.json.1"
	# The source itself is the app's business, not ours.
	[[ $(mode "$CFG") == 644 ]]
}

@test "backup_user_config: older backups are tightened, rotated ones included" {
	mkdir -p "$BACKUPS"
	chmod 755 "$BACKUPS"
	local i
	for i in 1 2 3; do
		echo "v$i" > "$BACKUPS/claude_desktop_config.json.$i"
	done
	chmod 644 "$BACKUPS"/*
	echo '{"new":1}' > "$CFG"

	backup_user_config
	[[ $(mode "$BACKUPS") == 700 ]]
	for i in 1 2 3 4; do
		[[ $(mode "$BACKUPS/claude_desktop_config.json.$i") == 600 ]]
	done
	grep -qx v3 "$BACKUPS/claude_desktop_config.json.4"
}

@test "backup_user_config: an unchanged config still gets its old backups tightened" {
	echo '{"a":1}' > "$CFG"
	mkdir -p "$BACKUPS"
	cp "$CFG" "$BACKUPS/claude_desktop_config.json.1"
	chmod 644 "$BACKUPS/claude_desktop_config.json.1"

	backup_user_config
	[[ $(mode "$BACKUPS/claude_desktop_config.json.1") == 600 ]]
	[[ ! -e $BACKUPS/claude_desktop_config.json.2 ]]
}

@test "backup_user_config: the shell's umask is left as it was" {
	echo '{}' > "$CFG"
	backup_user_config
	[[ $(umask) == 0022 ]]
}
