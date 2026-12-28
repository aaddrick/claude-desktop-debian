#!/usr/bin/env bats
#
# check-claude-version-hardening.bats
# The nightly version checker handles text from outside the repo with a
# PAT that can push to main, push tags, and set repo variables.
# GHSA-rpx9-7387-pwmh showed two ways that went wrong, and these tests
# keep them from coming back:
#
#   1. Values from the official Packages index (and repo variables) were
#      spliced into run: scripts as ${{ }}, so a field could run as shell.
#      Now every value travels through env:. Asserted for
#      official-pool-recorder.yml too, which reads the same index.
#   2. The checkout persisted the PAT in .git/config for every step. Now
#      the checkout keeps no credentials and the PAT appears once, in
#      the push step.
#
# Like the other workflow suites, this reads the YAML with grep and awk
# rather than a YAML library; the shape test fails loudly if the parser
# stops seeing the run: blocks it expects.

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
WORKFLOW_DIR="${SCRIPT_DIR}/../.github/workflows"
CHECKER="${WORKFLOW_DIR}/check-claude-version.yml"
RECORDER="${WORKFLOW_DIR}/official-pool-recorder.yml"

# The lines of every run: script in workflow <1>, as `<line>: <text>`,
# comment lines dropped. A run: | or run: > block is every following
# line indented deeper than the run: key (blank lines included); a
# one-line run: value is that line.
run_lines() {
	awk '
		{
			match($0, /^ */)
			indent = RLENGTH
		}
		in_run && ($0 ~ /^ *$/ || indent > run_indent) {
			if ($0 !~ /^ *#/) print NR ": " $0
			next
		}
		{ in_run = 0 }
		/^ *(- )?run: *[|>][-+]?$/ {
			in_run = 1
			match($0, /^ *(- )?/)
			run_indent = RLENGTH
			next
		}
		/^ *(- )?run: / { print NR ": " $0 }
	' "$1"
}

uncommented() {
	grep -vE '^[[:space:]]*#' "$1" || true
}

@test "the parser sees the run: scripts it expects" {
	# Guards the tests below: a renamed file, or a parser that stops
	# seeing run: blocks, would otherwise pass them on empty input.
	local n
	n=$(run_lines "$CHECKER" | grep -c 'resolve_official_deb')
	(( n >= 2 ))
	n=$(run_lines "$CHECKER" | grep -c 'git push')
	(( n >= 2 ))
	n=$(run_lines "$RECORDER" | grep -c 'resolve_official_deb')
	(( n >= 2 ))
}

@test "the parser catches \${{ in a run: script (self-test)" {
	local f="$BATS_TEST_TMPDIR/wf.yml"
	cat > "$f" <<'EOF'
jobs:
  j:
    steps:
      - name: a
        env:
          OK: ${{ steps.x.outputs.y }}
        run: |
          # ${{ in a comment is fine }}
          echo "$OK"

          V="${{ steps.x.outputs.y }}"
      - run: echo "${{ vars.Z }}"
EOF
	run run_lines "$f"
	[[ $output == *'V="${{ steps.x.outputs.y }}"'* ]]
	[[ $output == *'echo "${{ vars.Z }}"'* ]]
	[[ $output != *'OK: ${{'* ]]
	[[ $output != *'in a comment'* ]]
}

@test "check-claude-version: no run: script expands \${{ }}" {
	run run_lines "$CHECKER"
	[[ $status -eq 0 ]]
	[[ $output != *'${{'* ]]
}

@test "official-pool-recorder: no run: script expands \${{ }}" {
	run run_lines "$RECORDER"
	[[ $status -eq 0 ]]
	[[ $output != *'${{'* ]]
}

@test "check-claude-version: the checkout keeps no credentials" {
	local checkout
	# The checkout step: from its uses: line to the next step.
	checkout=$(awk '
		/uses: actions\/checkout@/ { on = 1; print; next }
		on && /^ *- / { exit }
		on { print }
	' "$CHECKER")
	[[ -n $checkout ]]
	grep -qE '^[[:space:]]+persist-credentials:[[:space:]]+false' \
		<<< "$checkout"
	! grep -qE '^[[:space:]]+token:' <<< "$checkout"
}

@test "check-claude-version: the PAT appears once, in the push step" {
	local n
	n=$(uncommented "$CHECKER" | grep -c 'secrets\.GH_PAT')
	[[ $n -eq 1 ]]

	# The step that holds it is the one that pushes.
	local step
	step=$(awk '
		/^ *- name: / { name = $0 }
		/secrets\.GH_PAT/ && $0 !~ /^ *#/ { print name; exit }
	' "$CHECKER")
	[[ $step == *'Commit and push changes'* ]]
}
