# shellcheck shell=bash
#===============================================================================
# Cowork bwrap fallback — opt-in, runtime-gated on COWORK_VM_BACKEND=bwrap.
#
# The official client runs Cowork in a KVM microVM: its yukonSilver
# evaluator demands /dev/kvm + /dev/vhost-vsock, and on success it
# spawns a bundled native helper (`cowork-linux-helper -socket <path>`)
# that owns QEMU. Hosts without KVM/vsock — notably ChromeOS Crostini,
# whose Termina kernel blocks vhost_vsock outright (#772) — can never
# satisfy that gate, and upstream's own "install QEMU" hint can't fix a
# kernel-level block.
#
# This patch reinstates the pre-3.0.0 bubblewrap backend as an opt-in
# path. Every injected branch is gated on BOTH process.platform==="linux"
# AND process.env.COWORK_VM_BACKEND==="bwrap", so on an unflagged launch
# every injected branch evaluates false and the official code path runs
# unchanged — nothing changes for the KVM majority. When flagged:
#
#   A (evaluator)   — report yukonSilver "supported" so the Cowork tab
#                     un-grays and startVM's gate opens.
#   B (spawn swap)  — spawn `node cowork-vm-service.js -socket <path>`
#                     (system node; the official binary's RunAsNode fuse
#                     is off so it can't run the daemon itself) in place
#                     of the native helper. The daemon speaks the helper
#                     socket protocol (scripts/cowork-fallback/PROTOCOL.md)
#                     backed by bubblewrap instead of QEMU.
#   C1 (download)   — suppress the multi-GB VM-image download the bwrap
#                     backend has no use for.
#
# Every sub-patch fails the build when its anchor misses or is
# ambiguous, and nothing is written unless all three apply. A and B
# are load-bearing: without them the flag is silently broken. C1 only
# saves bandwidth, but its resolver has always failed the build on a
# miss, so its in-patch checks fail too: a warning in an auto-tagged
# build reaches nobody, and the bundle-wide retirement tripwire cannot
# see one sub-patch skipping while the others apply.
#
# There used to be a C2 for the warm VM-image prefetch. Its anchor left
# the bundle in 1.26832.0, and in 4.4212.0 the client never downloads a
# warm file at all: it only promotes one already on disk, from inside
# the downloadVM path C1 gates. It was deleted rather than left to warn
# on every build.
#
# The daemon ships in resources/ (next to app.asar), NOT inside the asar
# or app.asar.unpacked: the repack invariant requires the unpacked-file
# set to match upstream, and child_process can't exec from inside an
# asar. The launcher exports COWORK_NODE_PATH (detected system node) and
# only wires all this up when the user sets COWORK_VM_BACKEND=bwrap.
#
# Sourced by: build.sh
# Sourced globals: (none — each sub-patch resolves its own file via
#   _resolve_anchor_file, defined in app-asar.sh)
# Modifies globals: (none)
#
# The sub-patches shared one file through 1.24012.11. 1.26832.0 put
# each in a different one: A in an index2.chunk-*, B and C1 in two
# separate index.chunk-* (#820). They are resolved independently and
# may or may not coincide, so the node stage below reads and writes per
# file.
#===============================================================================

# Quote class: 1.26832.0 re-emitted nearly every string literal as a
# backtick template (#820).
_CB_Q='[`"'"'"']'

# C1's anchor shape. Read it as: the function head, then our own marker
# if a previous run left one, then a brace-fenced stretch of upstream
# body, then the `[downloadVM]` log literal that names the function.
#
# The node stage's `dlRe` spells the same shape a second time — it is a
# heredoc, so it cannot read these. The two must stay in step or the
# resolver picks a file the patch regex then declines to match; the
# cowork C1 tests in tests/patch-anchors.bats drive both through one
# call and are what actually pins them together.
#
# The literal terminus is what 1.46388.2 needed. Through 1.40609.1 the
# anchor ended on the yukonSilver destructure and its `return`; 1.46388.2
# folded the destructure into a helper (`EB().status`) and the anchor
# went to zero matches — the second time this one function took the
# whole build red (the first was 1.37937.1's `await X();` prelude). The
# log literal held across every reshape with only its delimiter moving,
# so it is the terminus now and the head→literal stretch is fenced
# rather than pinned to a statement shape. `[^{}]` is deliberately
# brace-fenced rather than `.`: it cannot cross a nested block or leave
# the function body, so the byte budget buys the function's own prelude
# and nothing structural. The one brace pair it admits is the
# destructure itself, so the 1.26832.0–1.40609.1 shapes still bind.
#
# The marker is braced (`if(...){return!1}`) rather than a bare
# `return!1;` statement, and that is load-bearing for the resolver, not
# style: the body fence would absorb a brace-free gate on a re-run, so
# the marker allowance would sit redundant until the gate plus a longer
# upstream prelude overran the budget — at which point the second pass
# fails at resolution, before the idempotency guard can fire. Braces in
# the gate make the allowance the only way past it, so dropping it goes
# red in the idempotency test instead of in a future build.
#
# The head admits an optional third parameter. 19.9903.0 added one, an
# options object with a `={}` default, and the old two-parameter head
# matched nothing (#1015). 19.28495.1 then gave the second parameter a
# `=new AbortController` default, and the head matched nothing again
# (#1021). Both defaults are spelled out as literals, not as any
# default, so a new parameter shape still stops the build.
#
# The tail is either of two log literals in that function. 19.56994.1
# dropped the "already in progress" line and kept the rest, so the
# anchor matched nothing (#1025). "The download" names the progress
# reporter, in the function since 19.9903.0. The older shapes only have
# the first one.
_CB_C1_HEAD='async function\s+[\w$]+\([\w$]+,[\w$]+'
_CB_C1_HEAD+='(?:=new AbortController)?(?:,[\w$]+=\{\})?\)\{'
_CB_C1_MARKER='(?:/\*cowork-bwrap-dl\*/if\([^{}]*\)\{return!1\})?'
_CB_C1_BODY='(?:[^{}]|\{yukonSilver:[\w$]+\}){0,240}?'
_CB_C1_TAIL='\[downloadVM\] (?:Download already in progress|The download)'

patch_cowork_bwrap() {
	echo 'Patching Cowork bwrap fallback (opt-in COWORK_VM_BACKEND=bwrap)...'

	local a_js b_js c1_js
	# Each resolution anchor below is deliberately chosen to survive its
	# own patch: patch A rewrites the function head, patch B rewrites the
	# spawn arguments, patch C1 injects after the opening brace. Anchoring
	# on the rewritten text would make the second run fail to resolve the
	# file at all, before the idempotency guards could fire.
	a_js=$(_resolve_anchor_file 'cowork A (platform dispatch)' \
		'return process\.platform,[\w$]+\(\)\}') || return 1
	b_js=$(_resolve_anchor_file 'cowork B (helper socket argv)' \
		"${_CB_Q}-socket${_CB_Q}") || return 1
	c1_js=$(_resolve_anchor_file 'cowork C1 (foreground download)' \
		"${_CB_C1_HEAD}${_CB_C1_MARKER}${_CB_C1_BODY}${_CB_C1_TAIL}") \
		|| return 1

	if A_JS="$a_js" B_JS="$b_js" C1_JS="$c1_js" \
		node << 'COWORK_BWRAP_PATCH'
const fs = require('fs');

// Sub-patches may share a file or not, depending on release. Route every
// read and write through one cache so a shared file is not read twice
// (which would drop the earlier sub-patch's edit) and each file is
// written exactly once at the end.
const files = new Map();
const load = p => {
    if (!files.has(p)) files.set(p, fs.readFileSync(p, 'utf8'));
    return files.get(p);
};
const save = (p, c) => files.set(p, c);

const aJs = process.env.A_JS;
const bJs = process.env.B_JS;
const c1Js = process.env.C1_JS;

// The runtime gate shared by every injected branch. Unflagged launches
// never enter any of them, so the official path ships unchanged. Our own
// injected JS keeps double quotes: it is valid under either upstream
// emission style.
const GATE =
    'process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"';

// q(): match an upstream literal under any delimiter. 1.26832.0 swapped
// the minifier and re-emitted nearly every string as a backtick template
// (#820).
const q = s => '[`"\']' + s + '[`"\']';

let anchorFailed = false;

// ---------------------------------------------------------------------
// Patch A: yukonSilver evaluator — report "supported" when flagged.
//
// The Linux support computer is reached through a platform-dispatch
// wrapper whose whole body is `return process.platform,Cen()` (the
// `process.platform,` is a discarded comma-expression left by upstream
// minification — a stable, unique anchor). Injecting a flagged early
// return here covers BOTH consumers of the evaluator: the renderer's
// Cowork-tab visibility and startVM's execution gate.
// ---------------------------------------------------------------------
const evalRe =
    /function\s+([\w$]+)\(\)\{return process\.platform,([\w$]+)\(\)\}/;
let codeA = load(aJs);
if (new RegExp('return\\{status:"supported"\\};return process\\.platform,')
        .test(codeA)) {
    console.log('  A: evaluator already gated (supported when flagged)');
} else {
    // Fail loud if upstream ever grows a second platform-dispatch of
    // this exact shape — a blind first-match swap would be wrong.
    const evalAll = [...codeA.matchAll(new RegExp(evalRe, 'g'))];
    const m = evalAll.length === 1 ? evalAll[0] : null;
    if (evalAll.length > 1) {
        console.log('  A: FATAL — yukonSilver platform-dispatch anchor ' +
            'matched ' + evalAll.length + ' sites, expected exactly 1');
        anchorFailed = true;
    } else if (m) {
        const replacement = 'function ' + m[1] + '(){if(' + GATE +
            ')return{status:"supported"};return process.platform,' +
            m[2] + '()}';
        // () => replacement: "$" is legal in minified identifiers, and
        // a string replacement would reinterpret $1/$&-style sequences
        // inside a captured name as substitution patterns — silently
        // corrupting the bundle (the $ trap in
        // docs/learnings/patching-minified-js.md, replacement side).
        save(aJs, codeA.replace(evalRe, () => replacement));
        console.log('  A: gated yukonSilver evaluator -> supported ' +
            'when flagged (' + m[1] + '/' + m[2] + ')');
    } else {
        console.log('  A: FATAL — yukonSilver platform-dispatch anchor ' +
            '(function X(){return process.platform,Y()}) not found');
        anchorFailed = true;
    }
}

// ---------------------------------------------------------------------
// Patch B: helper spawn swap.
//
// Official: IE.spawn(A,["-socket",Vie()],{stdio:["pipe","pipe","pipe"]})
//   A    = native helper path (kMt(), resources/cowork-linux-helper)
//   Vie  = $XDG_RUNTIME_DIR/claude-cowork-vm.sock
// When flagged, spawn the Node daemon instead: system node (from
// COWORK_NODE_PATH, exported by the launcher) running the daemon shipped
// at resources/cowork-vm-service.js, with the same -socket argv appended.
// The client's restart-backoff wraps this call, so respawns route
// through the swap too. Identifiers (IE, A, Vie) are captured, not
// hardcoded.
// ---------------------------------------------------------------------
let codeB = load(bJs);
if (codeB.includes('/*cowork-bwrap-spawn*/')) {
    console.log('  B: helper spawn swap already applied');
} else {
    // The callee is captured whole rather than as an object plus a
    // literal `.spawn`: 1.24012.11 emitted `IE.spawn(`, 1.26832.0 emits
    // the bundler's indirect-call form `(0,ye.spawn)(`. Both are valid
    // call expressions, so re-emitting the captured text verbatim works
    // for either.
    const callee = String.raw`((?:\(0,\s*[\w$]+(?:\.[\w$]+)*\)|[\w$]+\.spawn))`;
    const spawnRe = new RegExp(
        callee + String.raw`\(([\w$]+),\[\s*` + q('-socket') +
        String.raw`\s*,\s*([\w$]+)\(\)\s*\]\s*,\s*\{\s*stdio:\s*\[\s*` +
        q('pipe') + '\\s*,\\s*' + q('pipe') + '\\s*,\\s*' + q('pipe') +
        String.raw`\s*\]\s*\}\)`);
    // Assert the helper-spawn shape is unique before swapping — a blind
    // first-match replace would half-patch if upstream duplicates it.
    const spawnAll = [...codeB.matchAll(new RegExp(spawnRe, 'g'))];
    const m = spawnAll.length === 1 ? spawnAll[0] : null;
    if (spawnAll.length > 1) {
        console.log('  B: FATAL — helper spawn anchor matched ' +
            spawnAll.length + ' sites, expected exactly 1');
        anchorFailed = true;
    } else if (m) {
        const spawnCall = m[1], helperPath = m[2], sockFn = m[3];
        const flagged = '(' + GATE + ')';
        const daemon =
            'require("path").join(process.resourcesPath,' +
            '"cowork-vm-service.js")';
        const cmd = flagged +
            '?(process.env.COWORK_NODE_PATH||"node"):' + helperPath;
        const args = flagged +
            '?[' + daemon + ',"-socket",' + sockFn + '()]' +
            ':["-socket",' + sockFn + '()]';
        const replacement = '/*cowork-bwrap-spawn*/' + spawnCall +
            '(' + cmd + ',' + args +
            ',{stdio:["pipe","pipe","pipe"]})';
        // () => replacement: same $-in-identifier trap as Patch A.
        save(bJs, codeB.replace(spawnRe, () => replacement));
        console.log('  B: swapped helper spawn -> node daemon when ' +
            'flagged (' + spawnCall + '/' + helperPath + '/' + sockFn + ')');
    } else {
        console.log('  B: FATAL — helper spawn anchor ' +
            '(X.spawn(P,[`-socket`,S()],{stdio:[...]}))  not found');
        anchorFailed = true;
    }
}

// ---------------------------------------------------------------------
// Patch C1: suppress the VM-image download on the bwrap path. The
// downloader gates on yukonSilver being supported — which Patch A now
// makes true — so guard it at its function head.
// ---------------------------------------------------------------------
// Foreground:
//   1.24012.11: async function OzA(A,e){const{yukonSilver:t}=sM();
//               return(A==null?void 0:A.status)!=="supported"?!1:...
//   1.26832.0:  async function ut(e,n){let{yukonSilver:r}=p.n();
//               return r?.status===`supported`?(...)
//   1.37937.1:  async function QH(e,t){await nB();let{yukonSilver:r}=iB();
//               return r?.status===`supported`&&(...HH?(J.info(`[downloadVM]
//               Download already in progress, waiting...`),HH):...
//   1.46388.2:  async function YU(e,t){return await wB(),EB().status===
//               "supported"&&(...IU?(J.info("[downloadVM] Download
//               already in progress, waiting..."),IU):...
//   19.9903.0:  async function ERc(e,t,r={}){return await JH(),ZH()
//               .status==="supported"&&(...B3?(Q.info("[downloadVM]
//               Download already in progress, waiting..."),CLc?.join(r),
//               B3):...
//   19.56994.1: async function Ell(e,t=new AbortController,r={}){if(
//               await mW(),gW().status!=="supported")return!1;if(...X3)
//               return Scl?.join(r),X3;...let i=sKr("[downloadVM] The
//               download",r);...
//
// Three reshapes have taken this anchor to zero matches. 1.37937.1 put a
// statement between the opening brace and the destructure, which the
// old adjacency requirement rejected (red for four upstream bumps).
// 1.46388.2 then removed the destructure altogether — the status now
// comes off a helper call — so an anchor ending on `{yukonSilver:` had
// nothing left to end on. 19.9903.0 then added an options
// parameter (`r={}`), which the two-parameter head rejected (#1015), so
// the head now admits one. The `[downloadVM]` log literal is the one
// token that survived all three, with only its delimiter moving, so the
// anchor now runs from the function head to that literal across a
// brace-fenced body. 19.56994.1 then dropped that literal, so the tail
// admits a second one from the same function (#1025). The same shape
// is spelled once more in `_CB_C1_HEAD`/`_CB_C1_BODY`/`_CB_C1_TAIL` on
// the shell side, for the file resolver; keep the two in step. See that
// comment for why the fence is `[^{}]` rather than `.`-based, and why
// it admits exactly one brace pair (the destructure the older shapes
// still carry).
//
// The status guard INVERTED between 1.24012.11 and 1.26832.0 (a !==
// early-false became a === proceed). The injection point is still the
// opening brace, ahead of any comparison, so the gate short-circuits
// either polarity; the body between is captured and re-emitted
// verbatim, never interpreted. A pattern that keyed on the comparison
// itself could bind the wrong function and install the gate backwards
// — the literal is the binding, not the guard.
const dlSrc =
    String.raw`(async function\s+[\w$]+\([\w$]+,[\w$]+` +
    String.raw`(?:=new AbortController)?(?:,[\w$]+=\{\})?\)\{)` +
    String.raw`((?:[^{}]|\{yukonSilver:[\w$]+\}){0,240}?` +
    String.raw`\[downloadVM\] (?:Download already in progress|The download))`;
const dlRe = new RegExp(dlSrc);
let codeC1 = load(c1Js);
// The prelude allowance widened this pattern, so assert it still binds
// exactly one function rather than trusting `replace()`'s first match.
// A second same-shaped call site is upstream growing a consumer we have
// not reasoned about, which fails the build rather than a coin flip.
const dlAll = [...codeC1.matchAll(new RegExp(dlSrc, 'g'))];
if (codeC1.includes('/*cowork-bwrap-dl*/')) {
    console.log('  C1: foreground download block already applied');
} else if (dlAll.length > 1) {
    console.log('  C1: FATAL — foreground download anchor matched ' +
        dlAll.length + ' sites; refusing to guess. Re-derive the anchor.');
    anchorFailed = true;
} else if (dlAll.length === 1) {
    // Braced on purpose: the resolver's body fence must not be able to
    // swallow this on a re-run (see _CB_C1_MARKER on the shell side).
    save(c1Js, codeC1.replace(dlRe,
        '$1/*cowork-bwrap-dl*/if(' + GATE + '){return!1}$2'));
    console.log('  C1: blocked foreground VM download when flagged');
} else {
    console.log('  C1: FATAL — foreground download anchor not found; ' +
        'flagged runs would download an unused VM image');
    anchorFailed = true;
}

if (anchorFailed) {
    console.log('  One or more anchors (A/B/C1) missed — ' +
        'refusing to ship a half-patched bwrap fallback.');
    process.exit(1);
}

for (const [path, contents] of files) fs.writeFileSync(path, contents);
COWORK_BWRAP_PATCH
	then
		echo 'Cowork bwrap fallback patch applied'
	else
		echo 'ERROR: Cowork bwrap patch failed. The opt-in' \
			'COWORK_VM_BACKEND=bwrap path (#772, ChromeOS/Crostini and' \
			'other KVM-less hosts) would be broken. Update the anchors' \
			'in scripts/patches/cowork-bwrap.sh against the new bundle' \
			'before shipping.' >&2
		return 1
	fi
	echo '##############################################################'
}
