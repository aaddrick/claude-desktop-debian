#!/usr/bin/env bats
#
# tools/anchor-fuzz: the patch-anchor fuzzer.
#
# What these tests guard is the fuzzer's verdict, not any patch: a
# fuzzer whose oracle calls a wrong edit "ok" is worse than none, because
# its green matrix reads as evidence the anchors are robust. So most
# tests below run deliberately broken stand-in patches and assert the
# classification they must earn (MISAPPLY, PARTIAL, CORRUPT, FAIL,
# NOOP), and the variant tests pin that each rewrite keeps the meaning
# of the code it rewrites (canon-equal) while really changing its bytes.
#
# The fixture tree in tests/fixtures/anchor-fuzz/bundle holds small
# anchor regions in the 6.28899.6 shape (names and literals as shipped,
# context reduced to what the patches read) — never the bundle itself.

# JS snippets hold ` and ${...} that must reach node unexpanded.
# shellcheck disable=SC2016

setup() {
	fuzz_dir="$BATS_TEST_DIRNAME/../tools/anchor-fuzz"
	fixture="$BATS_TEST_DIRNAME/fixtures/anchor-fuzz/bundle"
	repo_root="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

	if ! node --expose-internals -e \
		"require('$fuzz_dir/lib/js.js')" 2>/dev/null; then
		skip 'no acorn: node lacks internal acorn and none is installed'
	fi

	# A repo whose scripts/patches is the real one plus an override file
	# sourced last, so a test can swap in a broken patch function.
	fake_repo="$BATS_TEST_TMPDIR/repo"
	mkdir -p "$fake_repo/scripts/patches"
	local f
	for f in "$repo_root"/scripts/patches/*.sh; do
		ln -s "$f" "$fake_repo/scripts/patches/${f##*/}"
	done
}

# Run the fuzzer. $1 = repo, rest = extra args.
_fuzz() {
	local repo="$1"
	shift
	run node --expose-internals "$fuzz_dir/anchor-fuzz.js" \
		--build "$fixture" --repo "$repo" \
		--json "$BATS_TEST_TMPDIR/out.json" "$@"
}

# Result for one patch/variant pair from the last --json.
_result() {
	node -e '
		const r = require(process.argv[1]).find((x) =>
			x.patch === process.argv[2] && x.variant === process.argv[3]);
		console.log(r ? r.result : "none");
	' "$BATS_TEST_TMPDIR/out.json" "$1" "${2:-identity}"
}

# Define a replacement patch function, sourced after the real ones.
_override() {
	printf '%s\n' "$1" > "$fake_repo/scripts/patches/zz-override.sh"
}

# Rewrite JS with one variant: $1 = variant, $2 = code. Prints the result.
_variant() {
	node --expose-internals -e '
		const { tokenize, parse } = require(process.argv[1] + "/lib/js");
		const { VARIANTS } = require(process.argv[1] + "/lib/variants");
		const { applyEdits } = require(process.argv[1] + "/anchor-fuzz");
		const src = process.argv[3];
		const toks = tokenize(src);
		const env = { src, toks, from: 0, to: src.length, ast: parse(src) };
		const ctx = { renames: new Map(), chains: new Map(), n: 0,
			fresh(p) { return p[0] + (this.n++); } };
		process.stdout.write(applyEdits(src,
			VARIANTS[process.argv[2]](env, ctx)).out);
	' "$fuzz_dir" "$1" "$2"
}

# canon(a) === canon(b)
_same() {
	node --expose-internals -e '
		const { canon } = require(process.argv[1] + "/lib/js");
		process.exit(canon(process.argv[2]) === canon(process.argv[3]) ? 0 : 1);
	' "$fuzz_dir" "$1" "$2"
}

# =============================================================================
# Variants: each rewrite changes bytes but not meaning
# =============================================================================

@test "variant: rename is consistent and spares properties and keys" {
	run _variant rename 'a.b(a,{c:1},process.env)'
	[[ $status -eq 0 ]]
	[[ $output == 'zQ0.b(zQ0,{c:1},process.env)' ]]
}

@test "variant: quote-backtick skips object keys and bodies holding a quote" {
	run _variant quote-backtick 'f("a",{"k":1},"it'\''s")'
	[[ $output == 'f(`a`,{"k":1},"it'\''s")' ]]
}

@test "variant: call-indirect and call-direct are inverses" {
	run _variant call-indirect 'x=n.join(a,b)'
	[[ $output == 'x=(0,n.join)(a,b)' ]]
	run _variant call-direct "$output"
	[[ $output == 'x=n.join(a,b)' ]]
}

@test "variant: call-direct leaves a call's argument list alone" {
	# f(0,n.join)(x) is f called with two arguments, not an indirect call
	run _variant call-direct 'f(0,n.join)(x)'
	[[ $output == 'f(0,n.join)(x)' ]]
}

@test "variant: optional-chain spares assignment targets and new" {
	run _variant optional-chain 'a.b=c.d;new e.f();g.h++;i.j()'
	[[ $output == 'a.b=c?.d;new e.f();g.h++;i?.j()' ]]
}

@test "variant: bool-words keeps keywords apart" {
	run _variant bool-words 'return!0,x=!1'
	[[ $output == 'return true,x=false' ]]
}

@test "variant: key-order reverses plain members only" {
	run _variant key-order 'x={a:1,b:2};y={a,b:2};z={...q,c:3}'
	[[ $output == 'x={b:2,a:1};y={a,b:2};z={...q,c:3}' ]]
}

@test "variant: spaced and beautified never touch template text" {
	run _variant spaced 'f(`a ${b} c`)'
	[[ $output == 'f ( `a ${ b } c` )' ]]
	run _variant beautified 'f(`x,${y};z`);g()'
	[[ $output == *'`x,${ y };z`'* ]]
}

@test "variant: every rewrite stays canon-equal to its source" {
	local src='function F(e,t){return(0,n.join)(e,"a"),t.b.c?.d(!0,{k:1})}'
	local v out
	for v in rename quote-single quote-backtick spaced beautified \
		call-indirect call-direct optional-chain bool-words arrow-parens; do
		out=$(_variant "$v" "$src")
		node --expose-internals -e \
			"require('$fuzz_dir/lib/js').parse(process.argv[1])" "$out"
		# renames change names, so compare those structurally elsewhere
		[[ $v == rename ]] && continue
		_same "$src" "$out" || {
			echo "variant $v changed meaning: $out"
			return 1
		}
	done
}

@test "canon: (0,x.y)( and x?.y( read as x.y(; true as !0; quotes as JSON" {
	_same '(0,n.join)(`a`,true)' 'n?.join("a",!0)'
	run _same 'f(0,n.join)(x)' 'f(n.join)(x)'
	[[ $status -ne 0 ]]
}

# =============================================================================
# The real patches on the fixture
# =============================================================================

@test "identity: every real patch applies cleanly to the fixture" {
	_fuzz "$repo_root" --variant identity
	echo "$output"
	[[ $status -eq 0 ]]
	[[ $output == *'OK=6'* ]]
}

@test "identity: C1 is found by its second literal (19.56994.1)" {
	# That release dropped the "already in progress" line (#1025). The
	# site map has to follow the anchor, or the identity row goes red.
	cp -r "$fixture" "$BATS_TEST_TMPDIR/bundle"
	fixture="$BATS_TEST_TMPDIR/bundle"
	sed -i 's/Download already in progress, waiting\.\.\./The download/' \
		"$fixture"/*.js
	grep -qF '[downloadVM] The download' "$fixture"/*.js
	_fuzz "$repo_root" --variant identity --patch patch_cowork_bwrap
	echo "$output"
	[[ $status -eq 0 ]]
	[[ $(_result patch_cowork_bwrap) == OK ]]
}

@test "identity not all OK exits 3, so a stale site map cannot pass" {
	_override 'patch_cowork_firmware_probe() { return 1; }'
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	[[ $status -eq 3 ]]
}

# =============================================================================
# Classification: broken stand-ins must earn the verdict they deserve
# =============================================================================

@test "classify: a non-zero exit is FAIL (safe)" {
	_override 'patch_cowork_firmware_probe() { return 1; }'
	_fuzz "$fake_repo" --variant identity,spaced \
		--patch patch_cowork_firmware_probe
	[[ $(_result patch_cowork_firmware_probe spaced) == FAIL ]]
}

@test "classify: changing nothing is NOOP (safe)" {
	_override 'patch_cowork_firmware_probe() { :; }'
	_fuzz "$fake_repo" --variant spaced --patch patch_cowork_firmware_probe
	[[ $(_result patch_cowork_firmware_probe spaced) == NOOP ]]
}

@test "classify: the VARS map on the wrong replace is MISAPPLY" {
	# The real patch, but the -code.bin map lands before the AAVMF
	# replace instead of after it: same bytes added, wrong shape.
	cat > "$fake_repo/scripts/patches/zz-override.sh" <<-EOF
	patch_cowork_firmware_probe() {
		(source "$repo_root/scripts/patches/cowork-firmware-probe.sh" &&
			_patch_cowork_firmware_list) || return
		sed -i 's/\.replace("OVMF_CODE","OVMF_VARS")/&.replace("-code.bin","-vars.bin")/' \\
			app.asar.contents/.vite/build/index.chunk-main.js
	}
	EOF
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == MISAPPLY ]]
}

@test "classify: the array without the openSUSE path is MISAPPLY" {
	# The #884 array only: the #998 openSUSE path is missing.
	cat > "$fake_repo/scripts/patches/zz-override.sh" <<-EOF
	patch_cowork_firmware_probe() {
		(source "$repo_root/scripts/patches/cowork-firmware-probe.sh" &&
			_patch_cowork_firmware_vars) || return
		sed -i 's|"/usr/share/OVMF/OVMF_CODE.fd"\]|"/usr/share/OVMF/OVMF_CODE.fd","/usr/share/edk2/x64/OVMF_CODE.4m.fd","/usr/share/edk2/ovmf/OVMF_CODE.fd"]|' \\
			app.asar.contents/.vite/build/index.chunk-main.js
	}
	EOF
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == MISAPPLY ]]
}

@test "classify: an edit outside the patch's own sites is MISAPPLY" {
	# The real patch, plus one stray byte elsewhere in the same file.
	cat > "$fake_repo/scripts/patches/zz-override.sh" <<-EOF
	patch_cowork_firmware_probe() {
		(source "$repo_root/scripts/patches/cowork-firmware-probe.sh" &&
			patch_cowork_firmware_probe) || return
		sed -i 's/"TrayIcon.ico"/"TrayIcon2.ico"/' \\
			app.asar.contents/.vite/build/index.chunk-main.js
	}
	EOF
	# identity, not spaced: since #998 the VARS anchor stops safely on
	# the spaced bundle, so the real patch would never reach the sed.
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == MISAPPLY ]]
	[[ $output == *'bytes outside the patch sites changed'* ]]
}

@test "classify: touching a file the patch does not own is MISAPPLY" {
	cat > "$fake_repo/scripts/patches/zz-override.sh" <<-EOF
	patch_terminal_da_reply() {
		(source "$repo_root/scripts/patches/terminal-da-reply.sh" &&
			patch_terminal_da_reply) || return
		echo '//x' >> app.asar.contents/.vite/build/mainView.js
	}
	EOF
	_fuzz "$fake_repo" --variant identity --patch patch_terminal_da_reply
	echo "$output"
	[[ $(_result patch_terminal_da_reply identity) == MISAPPLY ]]
	[[ $output == *'mainView.js changed'* ]]
}

@test "classify: one site edited and the other skipped is PARTIAL" {
	# The firmware probe's array half only: the tripwire sees changed
	# bytes and lets it through, so only the oracle can catch this.
	_override 'patch_cowork_firmware_probe() {
		(source "'"$repo_root"'/scripts/patches/cowork-firmware-probe.sh" &&
			patch_cowork_firmware_probe) || return
		sed -i "s/\.replace(\"-code\.bin\",\"-vars\.bin\")//" \
			app.asar.contents/.vite/build/index.chunk-main.js
	}'
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == PARTIAL ]]
}

@test "classify: exit 0 with unparseable output is CORRUPT" {
	_override 'patch_cowork_firmware_probe() {
		sed -i "s/\"\/usr\/share\/OVMF\/OVMF_CODE.fd\"\]/&]/" \
			app.asar.contents/.vite/build/index.chunk-main.js
	}'
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == CORRUPT ]]
}

@test "classify: an edit inside a decoy comment is caught, real site or not" {
	# indexOf() takes the first hit: with a copy of the anchor in a
	# comment above the code, a first-match patch edits the comment.
	_override 'patch_cowork_firmware_probe() {
		INDEX_JS=app.asar.contents/.vite/build/index.chunk-main.js node -e "
			const fs = require(\"fs\"), f = process.env.INDEX_JS;
			let c = fs.readFileSync(f, \"utf8\");
			const a = \"\\\"/usr/share/OVMF/OVMF_CODE.fd\\\"]\";
			const i = c.indexOf(a) + a.length - 1;
			fs.writeFileSync(f, c.slice(0, i) + \",\\\"/x\\\"\" + c.slice(i));
		"
	}'
	_fuzz "$fake_repo" --variant identity,decoy-comment \
		--patch patch_cowork_firmware_probe
	echo "$output"
	[[ $(_result patch_cowork_firmware_probe identity) == MISAPPLY ]]
	[[ $(_result patch_cowork_firmware_probe decoy-comment) == MISAPPLY ]]
	[[ $output == *'inside a comment'* ]]
}

@test "--strict exits 2 on a dangerous result, 0 without it" {
	_override 'patch_cowork_firmware_probe() {
		(source "'"$repo_root"'/scripts/patches/cowork-firmware-probe.sh" &&
			patch_cowork_firmware_probe) || return
		sed -i "s/\.replace(\"-code\.bin\",\"-vars\.bin\")//" \
			app.asar.contents/.vite/build/index.chunk-main.js
	}'
	_fuzz "$fake_repo" --variant rename --patch patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	_fuzz "$fake_repo" --variant rename --patch patch_cowork_firmware_probe --strict
	[[ $status -eq 2 ]]
}

@test "the fixture never changes: runs work on copies" {
	local before
	before=$(cat "$fixture"/*.js | sha256sum)
	_fuzz "$repo_root" --variant identity,rename
	[[ $(cat "$fixture"/*.js | sha256sum) == "$before" ]]
}

@test "anchor-fuzz.sh --help prints the header" {
	run "$BATS_TEST_DIRNAME/../tools/anchor-fuzz.sh" --help
	[[ $status -eq 0 ]]
	[[ $output == *'Patch-anchor fuzzer'* ]]
	[[ $output == *'MISAPPLY'* ]]
}

@test "anchor-fuzz.sh stages its work tree under TMPDIR" {
	local tmp="$BATS_TEST_TMPDIR/elsewhere"
	mkdir -p "$tmp"
	run bash -c '
		source "$1"
		cleanup() { :; }
		tree_dir="$2/no-tree"
		TMPDIR="$3" stage_build
		echo "work_dir=$work_dir"
	' _ "$BATS_TEST_DIRNAME/../tools/anchor-fuzz.sh" "$BATS_TEST_TMPDIR" "$tmp"
	[[ $output == *"work_dir=$tmp/anchor-fuzz."* ]]
}

@test "classify: a run with no site checked is ORACLE, not OK" {
	# A stale site map leaves no oracle to run; a patch that warns and
	# changes nothing must not pass the identity row as OK.
	run node --expose-internals -e '
		const { classify } = require(process.argv[1] + "/anchor-fuzz");
		console.log(classify({ rc: 0, sites: [] }),
			classify({ rc: 0, sites: [{ state: "ok" }] }));
	' "$fuzz_dir"
	[[ $status -eq 0 ]]
	[[ $output == 'ORACLE OK' ]]
}

@test "a patch that deletes its own file is CORRUPT, not a crash" {
	_override 'patch_cowork_firmware_probe() {
	local f; for f in app.asar.contents/.vite/build/*.js; do
		grep -q AAVMF "$f" && rm -f "$f"; done; return 0; }'
	_fuzz "$fake_repo" --variant identity --patch patch_cowork_firmware_probe
	[[ $(_result patch_cowork_firmware_probe identity) == CORRUPT ]]
}

@test "an oracle that throws costs one cell, not the run" {
	# Preloaded before the fuzzer: patches.js is the same module the
	# fuzzer requires, so this swaps one real oracle for a throwing one.
	local pre="$BATS_TEST_TMPDIR/throw.js"
	printf '%s\n' \
		"const { PATCHES } = require('$fuzz_dir/lib/patches');" \
		'PATCHES.patch_cowork_firmware_probe.oracle = () => {' \
		"	throw new Error('boom');" \
		'};' > "$pre"
	run node --expose-internals -r "$pre" "$fuzz_dir/anchor-fuzz.js" \
		--build "$fixture" --repo "$repo_root" --variant identity \
		--json "$BATS_TEST_TMPDIR/out.json"
	# The identity row is not all OK, so exit 3 (not 1: no crash).
	[[ $status -eq 3 ]]
	# The throw is that cell's one site; it is not OK (its edit is
	# unaccounted for, so the stray check flags it), and every other
	# patch still gets its own verdict.
	run node -e '
		const recs = require(process.argv[1]);
		const fw = recs.find((r) =>
			r.patch === "patch_cowork_firmware_probe");
		const others = recs.filter((r) => r !== fw);
		console.log(others.length > 0 &&
			others.every((r) => r.result === "OK"),
			fw.result !== "OK",
			fw.sites.map((s) => `${s.state}: ${s.why}`).join());
	' "$BATS_TEST_TMPDIR/out.json"
	[[ $output == 'true true error: oracle threw: boom' ]]
}
