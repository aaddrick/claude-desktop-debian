#!/usr/bin/env bats
#
# tools/mutation-test.py against a tiny fixture (tests/fixtures/mutation):
# a mutant the fixture tests pin must be killed, one they don't must
# survive, the source tree must be left untouched, and a filter that
# matches no test must be an error rather than a 100%-survived report.

setup() {
	tool="$BATS_TEST_DIRNAME/../tools/mutation-test.py"
	fixture="$BATS_TEST_DIRNAME/fixtures/mutation"
	out="$BATS_TEST_TMPDIR/out"
	# The tool runs the fixture's own .bats files; reuse this bats.
	BATS=$(command -v bats || true)
	if [[ -z $BATS ]]; then
		BATS=$(dirname "$BATS_ROOT")/bin/bats
		[[ -x $BATS ]] || BATS="$BATS_ROOT/bin/bats"
	fi
	export BATS
	# The tests import tools/mutation-test.py; keep the .pyc that
	# leaves behind out of tools/__pycache__.
	export PYTHONDONTWRITEBYTECODE=1
}

_status_of() {
	# $1 = op, $2 = line → status of that mutant in report.json
	python3 - "$out/report.json" "$1" "$2" << 'EOF'
import json, sys
report, op, line = sys.argv[1], sys.argv[2], int(sys.argv[3])
for t in json.load(open(report)):
    for m in t["mutants"]:
        if m["op"] == op and m["line"] == line:
            print(m["status"])
EOF
}

@test "mutation-test: --list generates the expected operators" {
	run python3 "$tool" --root "$fixture" \
		--config "$fixture/targets.conf" --only fixture --list
	[[ $status -eq 0 ]]
	[[ $output == *$'check.sh:7\trelop -gt->-le\t[[ $1 -le 10 ]]'* ]]
	[[ $output == *$'check.sh:11\tstring empty\techo \'\''* ]]
	[[ $output == *$'check.sh:11\tdelete line\t:'* ]]
}

@test "mutation-test: pinned mutant killed, unpinned one survives" {
	cp "$fixture/check.sh" "$BATS_TEST_TMPDIR/before.sh"
	run python3 "$tool" --root "$fixture" \
		--config "$fixture/targets.conf" --only fixture --jobs 2 \
		--out "$out"
	[[ $status -eq 0 ]]
	[[ $(_status_of 'relop -gt->-le' 7) == killed ]]
	[[ $(_status_of 'string empty' 11) == survived ]]
	[[ $(_status_of 'delete line' 11) == survived ]]
	grep -q 'check.sh:11: \[string empty\]' "$out/survivors.txt"
	grep -q '| `fixture` |' "$out/summary.md"
	# The tool works on copies: the fixture itself is unchanged.
	cmp "$fixture/check.sh" "$BATS_TEST_TMPDIR/before.sh"
}

@test "mutation-test: a filter that runs no tests is an error" {
	run python3 "$tool" --root "$fixture" \
		--config "$fixture/targets.conf" --only filtered --out "$out"
	[[ $status -eq 2 ]]
	[[ $output == *'baseline ran 0 tests'* ]]
}

@test "mutation-test: --changed selects targets by script or test path" {
	run python3 "$tool" --root "$fixture" \
		--config "$fixture/targets.conf" --changed README.md --list
	[[ $status -eq 0 ]]
	[[ $output == 'no targets selected' ]]
	run python3 "$tool" --root "$fixture" \
		--config "$fixture/targets.conf" --only fixture \
		--changed tests/check.bats --list
	[[ $output == *'relop -gt->-le'* ]]
}

@test "mutation-test: heredoc bodies get JS operators; noise ops are filtered" {
	python3 - "$tool" << 'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("mt", sys.argv[1])
mt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mt)
# Heredoc bodies get the JS operators, not the shell ones.
_, ms = mt.generate("node << 'EOF'\nif (a === b && c) process.exit(1);\nEOF\n")
ops = sorted(m["op"] for m in ms)
assert ops == ["js &&->||", "js ===->!==", "js exit 1->0"], ops
# `|| true` -> `&& true` is equivalent without set -e: not generated.
_, ms = mt.generate("f() {\n\tx=$(cmd) || true\n}\n")
assert not [m for m in ms if m["op"].startswith("logic")], ms
# `if` inside a quoted message is not a statement.
_, ms = mt.generate("f() {\n\techo 'only if needed'\n}\n")
assert not [m for m in ms if m["op"].startswith("negate")], ms
EOF
}

# Loads tools/mutation-test.py as a module and runs the Python in $1
# with it bound to `mt`; $2.. become sys.argv[1:].
_mt_py() {
	local code=$1
	shift
	python3 -c "
import importlib.util, sys
spec = importlib.util.spec_from_file_location('mt', '$tool')
mt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mt)
$code" "$@"
}

# run_target on the fixture with run_tests stubbed: the relop mutant on
# line 7 times out under load, then gives $1 when re-run alone; every
# other mutant is killed. Prints the relop mutant's status, whether it
# was retried, how often it ran, then the timeout count and the score.
_timeout_run() {
	_mt_py '
import os
second, fixture, work = sys.argv[1:]
runs = []
def fake(copy, tests, flt, timeout, tmp, count=False):
    if count:
        return ("survived", 3)
    if "-le 10" in open(os.path.join(copy, "check.sh")).read():
        runs.append(1)
        return "timeout" if len(runs) == 1 else second
    return "killed"
mt.run_tests = fake
t = {"name": "fixture", "target": "check.sh", "tests": ["tests/check.bats"],
     "functions": [], "filter": ""}
r = mt.run_target(fixture, t, 2, 60, work, lambda m: None)
relop = [m for m in r["mutants"] if m["op"] == "relop -gt->-le"][0]
counts, pct = mt.score(r)
print(relop["status"], relop.get("retried"), len(runs), counts["timeout"],
      pct)
' "$1" "$fixture" "$BATS_TEST_TMPDIR"
}

@test "mutation-test: a timeout is re-run alone, and that result counts" {
	run _timeout_run survived
	[[ $status -eq 0 ]]
	read -r st retried n timeouts pct <<< "$output"
	[[ $st == survived && $retried == True && $n == 2 && $timeouts == 0 ]]
	[[ $pct != 100.0 ]]
}

@test "mutation-test: a mutant that times out twice is listed, not scored" {
	run _timeout_run timeout
	[[ $status -eq 0 ]]
	read -r st retried n timeouts pct <<< "$output"
	[[ $st == timeout && $n == 2 && $timeouts == 1 ]]
	# Every scored mutant was killed: the timeout neither lowers the
	# score nor counts as a detection.
	[[ $pct == 100.0 ]]
}

@test "mutation-test: score is killed over killed + survived" {
	run _mt_py '
r = {"mutants": [{"status": s} for s in
     ("killed", "survived", "timeout", "timeout", "invalid")]}
print(mt.score(r)[1])
'
	[[ $output == 50.0 ]]
}

@test "mutation-test: the summary lists twice-timed-out mutants apart" {
	_mt_py '
m = lambda st, line: {"status": st, "line": line, "op": "o",
                      "original": "a", "mutated": "b"}
mt.write_reports([{"name": "x", "target": "x.sh", "seconds": 1,
                   "mutants": [m("killed", 2), m("timeout", 3)]}],
                 sys.argv[1])
' "$out"
	grep -q '1 timed out twice (not scored)' "$out/summary.md"
	grep -qF 'x.sh:3: [o] a  =>  b' "$out/summary.md"
	! grep -q 'x.sh:3' "$out/survivors.txt"
	grep -qF '| `x` | 2 | 1 | 0 | 1 | 0 | 100.0% |' "$out/summary.md"
}

@test "mutation-test: appstream-catalog is not a starting target" {
	! grep -qE '^appstream-catalog[[:space:]]*\|' \
		"$BATS_TEST_DIRNAME/../tools/mutation-targets.conf"
}


@test "mutation-test: dropping ! keeps the text before if" {
	run _mt_py '
_, ms = mt.generate("f() {\n\ta; if ! x; then :; fi\n\telse if ! y; then :; fi\n}\n")
for m in ms:
    if m["op"] == "negate if":
        print(m["mutated"])'
	[[ $status -eq 0 ]]
	[[ $output == *'a; if x; then :; fi'* ]]
	[[ $output == *'else if y; then :; fi'* ]]
	[[ $output != *'aif'* && $output != *'elseif'* ]]
}

@test "mutation-test: a here-string is not a heredoc" {
	# <<< has no body; reading it as <<WORD made every later line JS
	# up to a line equal to the word.
	run _mt_py '
_, ms = mt.generate("f() {\n\tread v <<< hello\n\t[[ $v == a ]] && z=1\n}\nhello\n")
print(sorted({(m["line"], m["kind"]) for m in ms}))'
	[[ $status -eq 0 ]]
	[[ $output == *"(3, 'sh')"* ]]
	[[ $output != *"'js'"* ]]
}

@test "mutation-test: run_tests reaps the test's process group" {
	# A test that leaves a background child behind (as a mutant that
	# drops a cleanup line would) must not outlive the run.
	local bin="$BATS_TEST_TMPDIR/bin"
	mkdir -p "$bin"
	printf '#!/bin/sh\nsleep 300 &\necho $! > "%s/child"\nexit 0\n' \
		"$BATS_TEST_TMPDIR" > "$bin/bats"
	chmod +x "$bin/bats"
	BATS="$bin/bats" run _mt_py '
print(mt.run_tests(sys.argv[1], ["t.bats"], None, 30, sys.argv[1]))' \
		"$BATS_TEST_TMPDIR"
	[[ $status -eq 0 ]]
	[[ $output == *survived* ]]
	local pid; pid=$(cat "$BATS_TEST_TMPDIR/child")
	sleep 0.2
	run kill -0 "$pid"
	[[ $status -ne 0 ]]
}

@test "mutation-test: every mutant runs on the original plus its own line" {
	# The finally in attempt() restores the target; without it a later
	# mutant would run on top of an earlier one in the same copy.
	run _mt_py '
import os
fixture, work = sys.argv[1:]
orig = open(os.path.join(fixture, "check.sh")).read().splitlines()
bad = []
def fake(copy, tests, flt, timeout, tmp, count=False):
    if count:
        return ("survived", 3)
    now = open(os.path.join(copy, "check.sh")).read().splitlines()
    if len(now) != len(orig) or sum(a != b for a, b in zip(now, orig)) != 1:
        bad.append(now)
    return "killed"
mt.run_tests = fake
t = {"name": "fixture", "target": "check.sh", "tests": ["tests/check.bats"],
     "functions": [], "filter": ""}
r = mt.run_target(fixture, t, 1, 60, work, lambda m: None)
print(len(r["mutants"]), len(bad))
' "$fixture" "$BATS_TEST_TMPDIR"
	[[ $status -eq 0 ]]
	read -r total bad <<< "$output"
	((total > 2)) && [[ $bad == 0 ]]
}

@test "mutation-test: a failing baseline is an error, not a report" {
	run _mt_py '
fixture, work = sys.argv[1:]
mt.run_tests = lambda *a, count=False: ("killed", 3) if count else "killed"
t = {"name": "fixture", "target": "check.sh", "tests": ["tests/check.bats"],
     "functions": [], "filter": ""}
r = mt.run_target(fixture, t, 1, 60, work, lambda m: None)
print(r.get("error"), len(r["mutants"]))
' "$fixture" "$BATS_TEST_TMPDIR"
	[[ $output == 'baseline killed'*' 0' ]]
}

@test "mutation-test: a mutant bash -n rejects is invalid, never run" {
	run _mt_py '
fixture, work = sys.argv[1:]
ran = []
def fake(copy, tests, flt, timeout, tmp, count=False):
    if count:
        return ("survived", 3)
    ran.append(1)
    return "killed"
mt.run_tests = fake
real = mt.generate
def gen(text, functions=None):
    lines, _ = real(text, functions)
    return lines, [{"line": 1, "op": "x", "kind": "sh", "original": "",
                    "mutated": "if then fi", "_new": "if then fi"}]
mt.generate = gen
t = {"name": "fixture", "target": "check.sh", "tests": ["tests/check.bats"],
     "functions": [], "filter": ""}
r = mt.run_target(fixture, t, 1, 60, work, lambda m: None)
print(r["mutants"][0]["status"], len(ran))
' "$fixture" "$BATS_TEST_TMPDIR"
	[[ $output == 'invalid 0' ]]
}

@test "mutation-test: the config filter column may contain |" {
	local conf="$BATS_TEST_TMPDIR/t.conf"
	printf '%s\n' '# comment' '' \
		'n | s.sh | a.bats b.bats | f,g | one|two' > "$conf"
	run _mt_py '
t = mt.read_config(sys.argv[1])[0]
print(t["tests"], t["functions"], t["filter"])
' "$conf"
	[[ $output == "['a.bats', 'b.bats'] ['f', 'g'] one|two" ]]
}

@test "mutation-test: functions limit mutants to those bodies, without repeats" {
	run _mt_py '
src = "a() {\n\t[[ $x -gt 1 ]] && y=1\n}\nb() {\n\t[[ $x -gt 1 ]] && y=1\n}\n"
_, ms = mt.generate(src, ["b"])
keys = [(m["line"], m["mutated"]) for m in ms]
print(sorted({m["line"] for m in ms}), len(keys) == len(set(keys)))
'
	[[ $output == '[5] True' ]]
}
