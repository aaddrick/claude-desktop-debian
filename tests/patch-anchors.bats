#!/usr/bin/env bats
#
# patch_quick_window / patch_virtiofsd_probe: asar patches that had no BATS coverage until #820, plus
# patch_cowork_firmware_probe (#884). Each is
# exercised against BOTH shipped shapes, because 1.26832.0 swapped the
# bundler and re-emitted the same code differently:
#
#   1.24012.11 — double-quoted literals, const, bare identifiers,
#                downleveled optional chaining
#   1.26832.0  — backtick templates, let, module-binding callees
#                (`p.n()`, `i.s()`), preserved optional chaining
#
# Every fixture below is copied from the shipped minified bytes of the
# release named in its comment, not hand-written, so a passing test means
# the anchor matches what upstream actually emits. The near-miss fixtures
# sit one edit from the anchor on purpose: loosening a regex turns their
# expected failure into a pass and goes red
# (docs/learnings/test-methodology-and-coverage.md).

setup() {
	for p in quick-window virtiofsd-probe cowork-firmware-probe \
		cowork-bwrap; do
		# shellcheck source=/dev/null
		source "$BATS_TEST_DIRNAME/../scripts/patches/$p.sh"
	done
	# _resolve_anchor_file: each patch resolves its own file (#820).
	# shellcheck source=scripts/patches/app-asar.sh
	source "$BATS_TEST_DIRNAME/../scripts/patches/app-asar.sh"

	BUILD="$BATS_TEST_TMPDIR/app.asar.contents/.vite/build"
	mkdir -p "$BUILD"
}

# $1 = chunk basename, $2 = contents
_chunk() {
	printf '%s\n' "$2" > "$BUILD/$1"
	cd "$BATS_TEST_TMPDIR" || return 1
}

# =============================================================================
# quick-window
# =============================================================================

# 1.24012.11 shipped bytes: quick var `er`, double-quoted "pop-up-menu",
# the `N6()||er.hide()` site, and the QuickEntry submit path whose show()
# call reads `n1()||exports.mainWindow.show()`.
QW_OLD='function N6(){return!er||er.isDestroyed()}function nce(){N6()||er.hide()}
Il.QUICK_ENTRY),er.setAlwaysOnTop(!0,"pop-up-menu"),er.webContents;
_.info("[QuickEntry] Creating new chat with submit_quick_entry");n1()||exports.mainWindow.show()'

# 1.26832.0 shipped bytes: quick var `R`, backticked `pop-up-menu`, and a
# show() site whose focus check is the module binding `i.s`.
QW_NEW='function N6(){return!R||R.isDestroyed()}function nce(){N6()||R.hide()}
n.n.QUICK_ENTRY),R.setAlwaysOnTop(!0,`pop-up-menu`),R.webContents;
n.o.info(`[QuickEntry] Creating new chat with submit_quick_entry`);i.s()||i.f.show()'

@test "quick-window: applies to the 1.24012.11 double-quoted shape" {
	_chunk 'index.chunk-test.js' "$QW_OLD"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Found quick window variable: er'* ]]
	grep -qF 'er.blur(),er.hide()' "$BUILD/index.chunk-test.js"
}

@test "quick-window: applies to the 1.26832.0 backticked shape" {
	# The delimiter flip alone took this anchor to zero matches (#820).
	_chunk 'index.chunk-test.js' "$QW_NEW"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Found quick window variable: R'* ]]
	grep -qF 'R.blur(),R.hide()' "$BUILD/index.chunk-test.js"
}

@test "quick-window: leaves the submit path's show() call alone" {
	# The show() half is retired (#997): upstream shows the main window
	# unconditionally on send from 18.35363.2, so nothing on the submit
	# path is rewritten any more, even on a bundle that still has the
	# old focus-gated call.
	_chunk 'index.chunk-test.js' "$QW_NEW"
	patch_quick_window
	grep -qF 'i.s()||i.f.show()' "$BUILD/index.chunk-test.js"
	run grep -qF 'isVisible()' "$BUILD/index.chunk-test.js"
	[[ $status -ne 0 ]]
}

@test "quick-window: re-run is a no-op and warns about nothing" {
	_chunk 'index.chunk-test.js' "$QW_NEW"
	patch_quick_window
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'already patched'* ]]
	# A fully patched bundle must not emit a WARNING; a standing warning
	# on every rebuild trains the eye to ignore real ones.
	[[ $output != *'WARNING'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

@test "quick-window: decoy chunk without the call site is not selected" {
	# `pop-up-menu` occurs in two 1.26832.0 chunks; only one has the
	# setAlwaysOnTop call. Resolving on the bare string picks a decoy.
	_chunk 'index.chunk-decoy.js' 'n.o.info(`pop-up-menu opened`)'
	_chunk 'index.chunk-real.js' "$QW_NEW"
	run patch_quick_window
	[[ $status -eq 0 ]]
	grep -qF 'R.blur(),R.hide()' "$BUILD/index.chunk-real.js"
	run grep -qF 'blur()' "$BUILD/index.chunk-decoy.js"
	[[ $status -ne 0 ]]
}

# 2.19675.1 shipped bytes: an extra `rFr(mY)` call now sits between the
# QUICK_ENTRY tag and the setAlwaysOnTop call, and the submit path's
# show() site reads `Io()||Eo.show()`.
QW_2_19675='function fFr(){return!mY||mY.isDestroyed()}function pFr(){fFr()||mY.hide()}
Li.QUICK_ENTRY),rFr(mY),mY.setAlwaysOnTop(!0,"pop-up-menu"),mY.webContents
P.info("[QuickEntry] Creating new chat with submit_quick_entry");let n=DFr();if(!n)return P.info("[QuickEntry] mainView webContents unavailable; dropping payload"),!1;if(setTimeout((()=>{!Eo||Eo.isDestroyed()||(Io()||Eo.show(),Eo.focus(),B?.webContents?.focus(),_Fr())}),0),!n.isLoading()){'

# 2.19675.1 shipped bytes from index.chunk-Vk0jD3SM.js: a different
# pop-up window with the identical setAlwaysOnTop call and no QUICK_ENTRY.
QW_2_19675_SIBLING='c.webContents.setWindowOpenHandler((()=>({action:"deny"}))),c.setAlwaysOnTop(!0,"pop-up-menu"),p.for(c.webContents)'

@test "quick-window: sibling pop-up window with the same call is not selected" {
	# 2.19675.1 shipped a second pop-up-menu setAlwaysOnTop call in its
	# own chunk, so the call shape alone matched two files and every
	# build failed as ambiguous (#919).
	_chunk 'index.chunk-sibling.js' "$QW_2_19675_SIBLING"
	_chunk 'index.chunk-real.js' "$QW_2_19675"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Found quick window variable: mY'* ]]
	grep -qF 'mY.blur(),mY.hide()' "$BUILD/index.chunk-real.js"
	[[ "$(cat "$BUILD/index.chunk-sibling.js")" == "$QW_2_19675_SIBLING" ]]
}

# 18.35363.2 shipped bytes (index.chunk-2msQmYUI.js): the hide() site and
# QUICK_ENTRY anchor still match, and the submit path no longer carries a
# `<focusCheck>()||<win>.show()` call; the main window is shown
# unconditionally through showMainWindowForSend instead.
QW_18_35363='function y7(){return!_7||_7.isDestroyed()}function nKc(){y7()||_7.hide()}
gpi(_7),to(_7.webContents,eo.QUICK_ENTRY),Ogt(_7),_7.setAlwaysOnTop(!0,"pop-up-menu"),_7.webContents
H.info("[QuickEntry] Creating new chat with submit_quick_entry");let n=S7();if(!n)return NKc(void 0),!1;let r=TKc(n),i=Date.now()+QGc,a=!1,o=await jKc(t,i,"new chat");
function lKc(e){nB(),e.show(),e.focus()}'

# 18.57950.1 shipped bytes (index.chunk-BieBw9Nq.js): quick var `o7`.
QW_18_57950='function c7(){return!o7||o7.isDestroyed()}function wnl(){c7()||o7.hide()}
Grr(o7),Xa(o7.webContents,Ja.QUICK_ENTRY),tyt(o7),o7.setAlwaysOnTop(!0,"pop-up-menu"),o7.webContents
function Mnl(e){ED(),e.show(),e.focus()}'

@test "quick-window: applies to 18.35363.2, which has no show() site" {
	# With the show() half it fails closed here (#997); retired, the
	# blur half is the whole patch and applies cleanly.
	_chunk 'index.chunk-test.js' "$QW_18_35363"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Quick window patch applied'* ]]
	[[ $output != *'WARNING'* ]]
	grep -qF '_7.blur(),_7.hide()' "$BUILD/index.chunk-test.js"
	grep -qF 'nB(),e.show(),e.focus()' "$BUILD/index.chunk-test.js"
}

@test "quick-window: applies to the 18.57950.1 shape" {
	_chunk 'index.chunk-test.js' "$QW_18_57950"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Found quick window variable: o7'* ]]
	grep -qF 'c7()||((process.env.XDG_CURRENT_DESKTOP||"").toLowerCase().includes("kde")?(o7.blur(),o7.hide()):o7.hide())' \
		"$BUILD/index.chunk-test.js"
}

@test "quick-window: a second hide() site fails and edits nothing" {
	# The anchor-fuzz decoy-comment variant: the same helper bytes again
	# inside a comment. The global rewrite edited both; now the patch
	# must refuse to choose and leave the chunk as it was.
	local fixture="$QW_18_57950
/* c7()||o7.hide() */"
	_chunk 'index.chunk-test.js' "$fixture"
	run patch_quick_window
	[[ $status -ne 0 ]]
	[[ $output == *'expected exactly 1 quick window hide() site'*'found 2'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$fixture" ]]
}

@test "quick-window: a missing hide() site fails" {
	# Without the rewrite there is nothing left of the patch; failing
	# here names the site instead of leaving it to the tripwire.
	local fixture='Ja.QUICK_ENTRY),o7.setAlwaysOnTop(!0,"pop-up-menu"),o7.webContents'
	_chunk 'index.chunk-test.js' "$fixture"
	run patch_quick_window
	[[ $status -ne 0 ]]
	[[ $output == *'found 0'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$fixture" ]]
}

@test "quick-window: a \$ in the window variable is matched literally" {
	# Minified names may contain $; the escaped name must still match
	# exactly one site and leave a look-alike name (a$bc) alone.
	local fixture='function c7(){return!a$b||a$b.isDestroyed()}function wnl(){c7()||a$b.hide()}
Xa(a$b.webContents,Ja.QUICK_ENTRY),a$b.setAlwaysOnTop(!0,"pop-up-menu"),a$b.webContents
function z(){q()||a$bc.hide()}'
	_chunk 'index.chunk-test.js' "$fixture"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output == *'Found quick window variable: a$b'* ]]
	grep -qF 'c7()||((process.env.XDG_CURRENT_DESKTOP||"").toLowerCase().includes("kde")?(a$b.blur(),a$b.hide()):a$b.hide())' \
		"$BUILD/index.chunk-test.js"
	grep -qF 'q()||a$bc.hide()' "$BUILD/index.chunk-test.js"
}

@test "quick-window: whitespace after || is still one site" {
	local fixture="${QW_18_57950/c7()||o7.hide()/c7()|| 	o7.hide()}"
	_chunk 'index.chunk-test.js' "$fixture"
	run patch_quick_window
	[[ $status -eq 0 ]]
	grep -qF 'c7()||((process.env.XDG_CURRENT_DESKTOP||"").toLowerCase().includes("kde")?(o7.blur(),o7.hide()):o7.hide())' \
		"$BUILD/index.chunk-test.js"
}

@test "quick-window: one patched and one unpatched site fails" {
	# A re-run must not call a half-patched chunk "already patched":
	# the unpatched copy would ship without the KDE blur.
	_chunk 'index.chunk-test.js' "$QW_18_57950"
	patch_quick_window
	printf '%s\n' 'function x(){c7()||o7.hide()}' \
		>> "$BUILD/index.chunk-test.js"
	local before; before="$(cat "$BUILD/index.chunk-test.js")"
	run patch_quick_window
	[[ $status -ne 0 ]]
	[[ $output != *'already patched'* ]]
	[[ $output == *'found 1 unpatched and 1 patched'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$before" ]]
}

@test "quick-window: a longer name ending in the variable is not taken as patched" {
	# Ao7.blur(),o7.hide() elsewhere must not satisfy the re-run check
	# for o7.
	local fixture="$QW_18_57950
function y(){Ao7.blur(),o7.hide()}"
	_chunk 'index.chunk-test.js' "$fixture"
	run patch_quick_window
	[[ $status -eq 0 ]]
	[[ $output != *'already patched'* ]]
	grep -qF '(o7.blur(),o7.hide()):o7.hide())' "$BUILD/index.chunk-test.js"
}

@test "quick-window: a statement boundary breaks the QUICK_ENTRY anchor" {
	# Near miss: the same pieces split by `;` must not match, or the
	# gap would let QUICK_ENTRY anywhere earlier vouch for an unrelated
	# setAlwaysOnTop call.
	_chunk 'index.chunk-test.js' \
		'Li.QUICK_ENTRY);c.setAlwaysOnTop(!0,"pop-up-menu")'
	run patch_quick_window
	[[ $status -ne 0 ]]
	# Name the anchor: the submit anchor is absent from this fixture
	# too, so a bare 'matched no file' would pass on that miss alone.
	[[ $output == *"Anchor 'quick-window setAlwaysOnTop' matched no file"* ]]
}

# =============================================================================
# virtiofsd-probe
# =============================================================================

# 1.24012.11 shipped bytes: double-quoted probe array, and a resolver
# whose left operand is a bare identifier holding an awaited result.
VFSD_OLD='Gon=["/usr/libexec/virtiofsd","/usr/bin/virtiofsd"];async function Zon(){try{const e=await Ome();return(e==null?void 0:e.id)==="ubuntu"&&(e.versionId??"").startsWith("22.")}catch{return!1}}async function Kon(e){const t=await Qot(Gon);return t||(e?loe(Won,Y.constants.X_OK):null)}'

# 1.26832.0 shipped bytes: backticked array, preserved optional chaining,
# and the await inlined into the left operand of the ||.
VFSD_NEW='kT=[`/usr/libexec/virtiofsd`,`/usr/bin/virtiofsd`];async function AT(){try{let e=await fT();return e?.id===`ubuntu`&&(e.versionId??``).startsWith(`22.`)}catch{return!1}}async function jT(e){return await FT(kT)||(e?IT(TT,N.constants.X_OK):null)}'

@test "virtiofsd: un-gates the fallback on the 1.24012.11 shape" {
	_chunk 'index.chunk-test.js' "$VFSD_OLD"
	run patch_virtiofsd_probe
	[[ $status -eq 0 ]]
	grep -qF 'return t||loe(Won,Y.constants.X_OK)' \
		"$BUILD/index.chunk-test.js"
}

@test "virtiofsd: un-gates the fallback on the 1.26832.0 shape" {
	# The left operand became `await FT(kT)`; an anchor expecting a bare
	# identifier there leaves the Ubuntu-22 gate in place and re-opens
	# #771 on every other distro.
	_chunk 'index.chunk-test.js' "$VFSD_NEW"
	run patch_virtiofsd_probe
	[[ $status -eq 0 ]]
	grep -qF 'return await FT(kT)||IT(TT,N.constants.X_OK)' \
		"$BUILD/index.chunk-test.js"
	# The Ubuntu-only ternary must be gone, not merely bypassed.
	run grep -qF '(e?IT(TT,N.constants.X_OK):null)' \
		"$BUILD/index.chunk-test.js"
	[[ $status -ne 0 ]]
}

@test "virtiofsd: idempotent and byte-identical on re-run" {
	_chunk 'index.chunk-test.js' "$VFSD_NEW"
	patch_virtiofsd_probe
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_virtiofsd_probe
	[[ $status -eq 0 ]]
	[[ $output == *'already un-gated'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

@test "virtiofsd: missing probe array fails the build" {
	# An anchor miss here must stop the build, not warn: shipping without
	# the patch silently re-opens #771.
	_chunk 'index.chunk-test.js' 'var x=[`/usr/bin/qemu-system-x86_64`];'
	run patch_virtiofsd_probe
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
}

@test "virtiofsd: duplicated probe array fails the exactly-1 guard" {
	_chunk 'index.chunk-test.js' "$VFSD_NEW$VFSD_NEW"
	run patch_virtiofsd_probe
	[[ $status -ne 0 ]]
	[[ $output == *'found 2'* ]]
}

# =============================================================================
# cowork-firmware-probe (#884)
# =============================================================================

# 2.42304.0 shipped bytes: double quotes again, the aarch64 array beside
# the x86_64 one in the same ternary, and the virtiofsd array after it.
FW_242='var lTn=process.arch==="arm64"?"qemu-system-aarch64":"qemu-system-x86_64",uTn=process.arch==="arm64"?["/usr/share/AAVMF/AAVMF_CODE.fd"]:["/usr/share/OVMF/OVMF_CODE_4M.fd","/usr/share/OVMF/OVMF_CODE.fd"],dTn=["/usr/libexec/virtiofsd","/usr/bin/virtiofsd"];'

# 6.28899.6 shipped bytes: the VARS derivation, in the same chunk as the
# probe array, followed by the function that hands its result to the
# helper as firmwareVarsTemplatePath.
FW_VARS='function YCr(e){return e.replace("OVMF_CODE","OVMF_VARS").replace("AAVMF_CODE","AAVMF_VARS")}function XCr(){'

# A chunk carrying both anchors, as the shipped bundle does.
FW_CHUNK="$FW_242$FW_VARS"

# The same bytes with the backtick delimiters 1.26832.0's minifier used
# for every literal.
FW_TICK=${FW_CHUNK//\"/\`}

FW_PATCHED='["/usr/share/OVMF/OVMF_CODE_4M.fd","/usr/share/OVMF/OVMF_CODE.fd","/usr/share/edk2/x64/OVMF_CODE.4m.fd","/usr/share/edk2/ovmf/OVMF_CODE.fd","/usr/share/qemu/ovmf-x86_64-4m-code.bin"]'

FW_VARS_PATCHED='.replace("OVMF_CODE","OVMF_VARS").replace("AAVMF_CODE","AAVMF_VARS").replace("-code.bin","-vars.bin")}'

@test "firmware: appends the edk2 and openSUSE paths on the 2.42304.0 shape" {
	_chunk 'index.chunk-test.js' "$FW_CHUNK"
	run patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	# Official paths first, then Arch, EL and openSUSE.
	grep -qF ":$FW_PATCHED,dTn=" "$BUILD/index.chunk-test.js"
	# aarch64 is left alone.
	grep -qF '?["/usr/share/AAVMF/AAVMF_CODE.fd"]:' \
		"$BUILD/index.chunk-test.js"
}

@test "firmware: VARS derivation maps openSUSE -code.bin to -vars.bin" {
	_chunk 'index.chunk-test.js' "$FW_CHUNK"
	run patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	grep -qF "$FW_VARS_PATCHED" "$BUILD/index.chunk-test.js"
}

@test "firmware: keeps the bundle's delimiter (backtick shape)" {
	_chunk 'index.chunk-test.js' "$FW_TICK"
	run patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	grep -qF ":${FW_PATCHED//\"/\`},dTn=" "$BUILD/index.chunk-test.js"
	grep -qF "${FW_VARS_PATCHED//\"/\`}" "$BUILD/index.chunk-test.js"
}

@test "firmware: VARS derivation in its own chunk is still patched" {
	# Each edit resolves its own file, so a split must not break it.
	_chunk 'index.chunk-a.js' "$FW_242"
	_chunk 'index.chunk-b.js' "$FW_VARS"
	run patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	grep -qF ":$FW_PATCHED,dTn=" "$BUILD/index.chunk-a.js"
	grep -qF "$FW_VARS_PATCHED" "$BUILD/index.chunk-b.js"
}

@test "firmware: idempotent and byte-identical on re-run" {
	_chunk 'index.chunk-test.js' "$FW_CHUNK"
	patch_cowork_firmware_probe
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_firmware_probe
	[[ $status -eq 0 ]]
	[[ $output == *'already carries the extra paths'* ]]
	[[ $output == *'already maps -code.bin'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

@test "firmware: missing probe array fails the build" {
	_chunk 'index.chunk-test.js' \
		"var x=[\"/usr/share/OVMF/OVMF_CODE.fd\"];$FW_VARS"
	run patch_cowork_firmware_probe
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
}

@test "firmware: missing VARS derivation fails the build" {
	# One edit from the anchor: the AAVMF swap is gone. Without the
	# derivation the openSUSE path would boot with no VARS file.
	_chunk 'index.chunk-test.js' \
		"$FW_242${FW_VARS/.replace(\"AAVMF_CODE\",\"AAVMF_VARS\")/}"
	run patch_cowork_firmware_probe
	[[ $status -ne 0 ]]
	[[ $output == *"'OVMF VARS derivation' matched no file"* ]]
}

@test "firmware: duplicated probe array fails the exactly-1 guard" {
	_chunk 'index.chunk-test.js' "$FW_242$FW_CHUNK"
	run patch_cowork_firmware_probe
	[[ $status -ne 0 ]]
	[[ $output == *'found 2'* ]]
}

@test "firmware: duplicated VARS derivation fails the exactly-1 guard" {
	_chunk 'index.chunk-test.js' "$FW_CHUNK$FW_VARS"
	run patch_cowork_firmware_probe
	[[ $status -ne 0 ]]
	[[ $output == *'expected exactly 1 OVMF VARS derivation, found 2'* ]]
}

@test "firmware: an upstream-extended list fails instead of stacking" {
	# One edit from the anchor: upstream adds its own third path. The
	# patch must stop and ask for a re-check, not append behind it.
	_chunk 'index.chunk-test.js' \
		"${FW_CHUNK/OVMF_CODE.fd\"]/OVMF_CODE.fd\",\"/usr/share/qemu/OVMF.fd\"]}"
	run patch_cowork_firmware_probe
	[[ $status -ne 0 ]]
	[[ $output == *'unexpected extra entries'* ]]
}

# =============================================================================
# cowork-bwrap (C1 — foreground VM download)
#
# C1 is the anchor that has taken the whole build red twice. 1.37937.1
# inserted an `await X();` between the function head and the yukonSilver
# destructure the anchor spanned (red through 1.40609.1); 1.46388.2 then
# removed the destructure altogether, so an anchor ending on it had
# nothing left to end on. It now runs from the function head to the
# `[downloadVM]` log literal across a brace-fenced body. The fixtures
# pin that from both sides — the two shipped shapes it must match, and
# the near-misses it must still refuse.
#
# A and B resolve fatally before C1 runs, so every fixture carries all
# three anchors in one chunk (which is also how both releases ship them).
# =============================================================================

# 1.46388.2 shipped bytes (A: zxn/Rxn, B: (0,t.spawn)/RGt, C1: YU — no
# destructure, the status comes off a helper call, double-quoted).
CB_NEW='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function YU(e,t){return await wB(),EB().status==="supported"&&(Ir((0,n.join)(XU(),pIn),eB.sha).catch((()=>void 0)),IU?(J.info("[downloadVM] Download already in progress, waiting..."),IU):QU()?(HU(Jb.Ready),!1):(HU(Jb.Downloading),IU=IIn(e,t).then((e=>(HU(Jb.Ready),e))).catch((e=>{throw HU(Jb.NotDownloaded),new fIn(e)})).finally((()=>{IU=null})),IU))}'

# 1.37937.3 shipped bytes (A: y3t/v3t, B: (0,t.spawn)/Jj, C1: _on — the
# `await rB();` prelude, the destructure, backticked). Kept because the
# fence must stay a superset of what it already handled: the one brace
# pair it admits is this destructure, and dropping that allowance goes
# red here, not above.
CB_OLD='function y3t(){return process.platform,v3t()}
(0,t.spawn)(e,[`-socket`,Jj()],{stdio:[`pipe`,`pipe`,`pipe`]})
async function _on(e,t){await rB();let{yukonSilver:r}=aB();return r?.status===`supported`&&(ti((0,n.join)(eU(),ton),bz.sha).catch((()=>void 0)),HH?(J.info(`[downloadVM] Download already in progress, waiting...`),HH):tU()?(qH(tx.Ready),!1):(qH(tx.Downloading),HH=gon(e,t).then((e=>(qH(tx.Ready),e))).catch((e=>{throw qH(tx.NotDownloaded),new eon(e)})).finally((()=>{HH=null})),HH))}'

@test "cowork C1: applies to the 1.46388.2 helper-call shape" {
	# The regression: the destructure the old anchor ended on is gone,
	# so the anchor went to zero matches and _resolve_anchor_file failed
	# the build.
	_chunk 'index.chunk-test.js' "$CB_NEW"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	# The gate lands at the opening brace, ahead of upstream's status
	# check — polarity-agnostic by position.
	grep -qF 'async function YU(e,t){/*cowork-bwrap-dl*/if(process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"){return!1}return await wB(),EB().status==="supported"&&(' \
		"$BUILD/index.chunk-test.js"
}

# 19.9903.0 shipped bytes for C1 (ERc): a third parameter with a `={}`
# default, which the two-parameter head rejected and took the tag build
# red (#1015). A and B are the 1.46388.2 lines; they did not change
# shape.
CB_3ARG='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function ERc(e,t,r={}){return await JH(),ZH().status==="supported"&&(pa((0,n.join)(AZ(),N7t),VB.sha).catch((()=>void 0)),B3?(Q.info("[downloadVM] Download already in progress, waiting..."),CLc?.join(r),B3):DRc()?(ULc(Yl.Ready),!1):(ULc(Yl.Downloading),CLc=ayr("[downloadVM] The download",r),B3=TRc(e,t).then((e=>(ULc(Yl.Ready),e))).catch((e=>{throw ULc(Yl.NotDownloaded),vLc(e)})).finally((()=>{B3=null})),B3))}'

@test "cowork C1: applies to the 19.9903.0 three-parameter head" {
	_chunk 'index.chunk-test.js' "$CB_3ARG"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	grep -qF 'async function ERc(e,t,r={}){/*cowork-bwrap-dl*/if(process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"){return!1}return await JH(),ZH().status==="supported"&&(' \
		"$BUILD/index.chunk-test.js"
}

@test "cowork C1: three-parameter head is idempotent on re-run" {
	_chunk 'index.chunk-test.js' "$CB_3ARG"
	patch_cowork_bwrap
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: foreground download block already applied'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

# The same head with a non-empty default. Not a shape upstream has
# shipped: it is here so the third-parameter allowance stays exactly
# `,X={}` and cannot be loosened to any third argument unnoticed.
CB_3ARG_LOOSE='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function ERc(e,t,r={a:1}){return await JH(),ZH().status==="supported"&&(B3?(Q.info("[downloadVM] Download already in progress, waiting..."),B3):TRc(e,t))}'

@test "cowork C1: third parameter must be a bare {} default" {
	_chunk 'index.chunk-test.js' "$CB_3ARG_LOOSE"
	run patch_cowork_bwrap
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
	run grep -qF 'cowork-bwrap-dl' "$BUILD/index.chunk-test.js"
	[[ $status -ne 0 ]]
}

# 19.28495.1 shipped bytes for C1 (Jqc): the second parameter gained a
# `=new AbortController` default, which the head rejected and took the
# tag build red (#1021). A and B are the 1.46388.2 lines; they did not
# change shape.
CB_ABORT='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function Jqc(e,t=new AbortController,r={}){if(await mU(),gU().status!=="supported")return!1;if(Sa((0,n.join)(rX(),x9t),FH.sha).catch((()=>void 0)),B3)return Q.info("[downloadVM] Download already in progress, waiting..."),GKc?.join(r),B3;if(Yqc())return dqc(iu.Ready),!1;dqc(iu.Downloading);let i=QQn("[downloadVM] The download",r);return t.signal.addEventListener("abort",(()=>i.join())),GKc=i,B3=qqc(e,t).then((e=>(dqc(iu.Ready),e))).catch((e=>{throw dqc(iu.NotDownloaded),BKc(e)})).finally(gKc(t)).finally((()=>{B3=null})),B3}'

@test "cowork C1: applies to the 19.28495.1 AbortController head" {
	_chunk 'index.chunk-test.js' "$CB_ABORT"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	grep -qF 'async function Jqc(e,t=new AbortController,r={}){/*cowork-bwrap-dl*/if(process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"){return!1}if(await mU(),' \
		"$BUILD/index.chunk-test.js"
}

@test "cowork C1: AbortController head is idempotent on re-run" {
	_chunk 'index.chunk-test.js' "$CB_ABORT"
	patch_cowork_bwrap
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: foreground download block already applied'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

# The same head with another second-parameter default. Not a shape
# upstream has shipped: it is here so the allowance stays exactly
# `=new AbortController` and cannot be loosened to any default unnoticed.
CB_ABORT_LOOSE='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function Jqc(e,t=null,r={}){if(await mU(),gU().status!=="supported")return!1;if(B3)return Q.info("[downloadVM] Download already in progress, waiting..."),B3;return qqc(e,t)}'

@test "cowork C1: second parameter default must be new AbortController" {
	_chunk 'index.chunk-test.js' "$CB_ABORT_LOOSE"
	run patch_cowork_bwrap
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
	run grep -qF 'cowork-bwrap-dl' "$BUILD/index.chunk-test.js"
	[[ $status -ne 0 ]]
}

# 19.56994.1 shipped bytes for C1 (Ell): the "Download already in
# progress" line is gone, so the anchor lost its tail and the tag build
# went red (#1025). "The download" is the literal left in the function.
# A and B are the 1.46388.2 lines; they did not change shape.
CB_NOLOG='function zxn(){return process.platform,Rxn()}
(0,t.spawn)(e,["-socket",RGt()],{stdio:["pipe","pipe","pipe"]})
async function Ell(e,t=new AbortController,r={}){if(await mW(),gW().status!=="supported")return!1;if(_a((0,n.join)(JY(),N9t),FU.sha).catch((()=>void 0)),X3)return Scl?.join(r),X3;if(Dll())return Hcl(_u.Ready),!1;Hcl(_u.Downloading);let i=sKr("[downloadVM] The download",r);return t.signal.addEventListener("abort",(()=>i.join())),Scl=i,X3=Tll(e,t).then((e=>(Hcl(_u.Ready),e))).catch((e=>{throw Hcl(_u.NotDownloaded),hcl(e)})).finally(Fsl(t)).finally((()=>{X3=null})),X3}'

@test "cowork C1: applies to 19.56994.1, without the in-progress line" {
	_chunk 'index.chunk-test.js' "$CB_NOLOG"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	grep -qF 'async function Ell(e,t=new AbortController,r={}){/*cowork-bwrap-dl*/if(process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"){return!1}if(await mW(),' \
		"$BUILD/index.chunk-test.js"
}

@test "cowork C1: 19.56994.1 shape is idempotent on re-run" {
	_chunk 'index.chunk-test.js' "$CB_NOLOG"
	patch_cowork_bwrap
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: foreground download block already applied'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

# The bundle has other `[downloadVM]` lines, in the worker this function
# calls. Swapping one in keeps the tail from being loosened to the bare
# prefix unnoticed.
@test "cowork C1: another [downloadVM] line is not the tail" {
	_chunk 'index.chunk-test.js' \
		"${CB_NOLOG/The download/Insufficient disk space}"
	run patch_cowork_bwrap
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
	run grep -qF 'cowork-bwrap-dl' "$BUILD/index.chunk-test.js"
	[[ $status -ne 0 ]]
}

# A same-headed function with another `[downloadVM]` line, next to the
# real one. The resolver accepts the chunk either way, so this pins the
# node stage's own copy of the tail: loosened, it would count two sites.
@test "cowork C1: a neighbour with another [downloadVM] line is not counted" {
	_chunk 'index.chunk-test.js' "$CB_NOLOG
async function Tll(e,t){return Q.warn(\"[downloadVM] Insufficient disk space\"),e}"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	grep -qF 'async function Tll(e,t){return Q.warn(' \
		"$BUILD/index.chunk-test.js"
}

@test "cowork C1: still applies to the 1.37937.3 destructure shape" {
	_chunk 'index.chunk-test.js' "$CB_OLD"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: blocked foreground VM download when flagged'* ]]
	grep -qF 'async function _on(e,t){/*cowork-bwrap-dl*/if(process.platform==="linux"&&process.env.COWORK_VM_BACKEND==="bwrap"){return!1}await rB();let{yukonSilver:r}=aB();' \
		"$BUILD/index.chunk-test.js"
}

@test "cowork C1: idempotent and byte-identical on re-run" {
	# The resolution anchor has to survive its own patch: it tolerates
	# the injected /*cowork-bwrap-dl*/ gate between the function head
	# and the body it fences, or the second pass fails at resolution
	# before the idempotency guards can fire
	# (docs/learnings/patching-minified-js.md). The gate is braced so
	# the fence cannot absorb it by accident — drop the allowance and
	# this is the test that goes red.
	_chunk 'index.chunk-test.js' "$CB_NEW"
	patch_cowork_bwrap
	local first; first="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output == *'C1: foreground download block already applied'* ]]
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$first" ]]
}

@test "cowork C1: body fence does not cross a nested block" {
	# `[^{}]` is brace-fenced on purpose, and the one pair it admits is
	# spelled out as the yukonSilver destructure. A `.`-based body, or a
	# fence that admitted any `{...}` pair, would reach past this inner
	# block — or out of the function entirely, across its closing `}` —
	# and gate whatever head happens to sit within budget of the literal.
	local fenced='async function XU(e,t){if(e){t()}return J.info("[downloadVM] Download already in progress, waiting...")}'
	_chunk 'index.chunk-test.js' "${CB_NEW%$'\n'*}
$fenced"
	run patch_cowork_bwrap
	[[ $status -ne 0 ]]
	[[ $output == *'matched no file'* ]]
}

@test "cowork C1: two same-shaped sites fail instead of guessing" {
	# The literal is unique in every bundle so far, but the exactly-1
	# assertion is what turns a future second logger of it into a build
	# failure: replace() would silently take the first match. It used to
	# warn and ship with A and B applied and C1 skipped — green, and
	# invisible to the bundle-wide retirement tripwire.
	local dup='async function XH(e,t){return await wB(),EB().status==="supported"&&(z(),J.info("[downloadVM] Download already in progress, waiting..."))}'
	_chunk 'index.chunk-test.js' "$CB_NEW
$dup"
	local before; before="$(cat "$BUILD/index.chunk-test.js")"
	run patch_cowork_bwrap
	[[ $status -ne 0 ]]
	[[ $output == *'C1: FATAL'* ]]
	[[ $output == *'matched 2 sites'* ]]
	# Nothing is written, A and B included: no half-patched fallback.
	[[ "$(cat "$BUILD/index.chunk-test.js")" == "$before" ]]
}

@test "cowork C1: binds downloadVM when startVM shares the chunk" {
	# 1.40609.1+ ships downloadVM and startVM in the same chunk, and the
	# two open identically: same async head, same helper-call status
	# check. The only token that tells them apart is the
	# `[downloadVM] Download already in progress` log literal dlSrc ends
	# on. The shell-side resolver pins that literal via _CB_C1_TAIL, but
	# nothing above exercises the node-side dlRe against a same-headed
	# neighbour: drop the literal terminus from dlSrc and dlRe binds
	# both, and the exactly-1 guard fails the build.
	local start_vm='async function aU(e,t){return await wB(),EB().status==="supported"&&(J.warn("[startVM] no"),!1)}'
	_chunk 'index.chunk-test.js' "$CB_NEW
$start_vm"
	run patch_cowork_bwrap
	[[ $status -eq 0 ]]
	[[ $output != *'C1: FATAL'* ]]
	grep -qF 'async function YU(e,t){/*cowork-bwrap-dl*/' \
		"$BUILD/index.chunk-test.js"
	run grep -cF '/*cowork-bwrap-dl*/' "$BUILD/index.chunk-test.js"
	[[ $output == '1' ]]
}
