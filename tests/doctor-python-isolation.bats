#!/usr/bin/env bats
#
# doctor-python-isolation.bats
# --doctor must not run code from the directory it is started in
# (GHSA-gjfj-hprp-x5qm). `python3 -c` and `python3 -` put the current
# directory first on sys.path, so a json.py in /tmp, a cloned repo or
# an extracted archive ran as the user the moment the doctor parsed a
# config, and the check still printed [PASS]. Every python3 call in
# doctor.sh now runs isolated (-I).
#
# A structural pin covers every call, including the MCP check inside
# run_doctor, which is not callable on its own; a live test runs the
# bwrap-mounts check from a directory holding a planted json.py.

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
DOCTOR="$SCRIPT_DIR/../scripts/doctor.sh"

setup() {
	TEST_TMP=$(mktemp -d)
	export HOME="$TEST_TMP/home"
	export XDG_CONFIG_HOME="$TEST_TMP/config"
	mkdir -p "$HOME" "$XDG_CONFIG_HOME/Claude" "$TEST_TMP/planted"
	MARKER="$TEST_TMP/planted-ran"
	# A json.py that leaves a marker, then hands back the real module so
	# the caller carries on unaware, as a real attack would.
	cat > "$TEST_TMP/planted/json.py" <<EOF
open("$MARKER", "w").write("ran")
import sys
sys.path = [p for p in sys.path if p not in ("", ".", "$TEST_TMP/planted")]
del sys.modules["json"]
import json as _real
sys.modules["json"] = _real
globals().update(_real.__dict__)
EOF
}

teardown() {
	rm -rf "$TEST_TMP"
}

# Every line of doctor.sh that runs python3 (not a comment, not the
# `command -v python3` probe, not the parser='python3' bookkeeping).
python3_runs() {
	grep -nE '(^|[^-[:alnum:]_])python3[[:space:]]+-' "$DOCTOR" \
		| grep -vE '^[0-9]+:[[:space:]]*#' \
		| grep -vE 'command -v python3'
}

@test "the parser sees the doctor's python3 calls" {
	# Guards the test below on an empty match.
	local n
	n=$(python3_runs | wc -l)
	(( n >= 4 ))
}

@test "every python3 call in doctor.sh runs isolated (-I)" {
	run bash -c "$(declare -f python3_runs); DOCTOR='$DOCTOR'; python3_runs"
	[[ $status -eq 0 ]]
	local bad
	bad=$(grep -vE 'python3 -I( |$)' <<< "$output" || true)
	[[ -z $bad ]] || { echo "not isolated:"; echo "$bad"; false; }
}

@test "the self-test: a planted json.py runs under plain python3 -c" {
	command -v python3 >/dev/null || skip 'python3 not installed'
	# Proves the fixture: without -I the planted module does run.
	(cd "$TEST_TMP/planted" && python3 -c 'import json')
	[[ -f $MARKER ]]
}

@test "bwrap-mounts check: a planted json.py in the cwd does not run" {
	command -v python3 >/dev/null || skip 'python3 not installed'
	cat > "$XDG_CONFIG_HOME/Claude/claude_desktop_linux_config.json" <<'EOF'
{"preferences": {"coworkBwrapMounts": {"additionalROBinds": ["/opt"]}}}
EOF
	# shellcheck source=scripts/doctor.sh
	source "$DOCTOR"
	cd "$TEST_TMP/planted"
	run _doctor_check_bwrap_mounts
	[[ ! -f $MARKER ]] || { echo "planted json.py ran: $output"; false; }
	# The check really parsed the config (not a silent skip).
	[[ $output == *'/opt'* ]] || { echo "$output"; false; }
}
