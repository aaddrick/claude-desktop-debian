# shellcheck shell=bash
#===============================================================================
# Quick-window patch: KDE-gated blur() before hide() on the quick-entry
# pop-up so its isFocused() does not go stale after hiding.
#
# Sourced by: build.sh
# Sourced globals: (none — each part resolves its own file via
#   _resolve_anchor_file, defined in app-asar.sh)
# Modifies globals: (none)
#===============================================================================

# Quote class: 1.26832.0 swapped the minifier and re-emitted nearly every
# string literal as a backtick template, so a bare " in an anchor matches
# nothing (#820).
_QW_Q='[`"'"'"']'

patch_quick_window() {
	echo 'Patching quick window for Linux...'

	# Resolve on the full setAlwaysOnTop shape, not on "pop-up-menu"
	# alone — the bare literal also occurs in a sibling chunk that has no
	# call to rewrite. The QUICK_ENTRY prefix (the window-kind enum key
	# passed just before the call; a property name, so the minifier keeps
	# it) is required too: 2.19675.1 added a second pop-up window in its
	# own chunk with the identical setAlwaysOnTop call (#919). The gap
	# allows the extra call 2.19675.1 inserts between the two
	# (`Li.QUICK_ENTRY),rFr(mY),mY.setAlwaysOnTop`) but not a statement
	# boundary.
	local always_on_top_re="QUICK_ENTRY\\)[^;]{0,200}?"
	always_on_top_re+="\\K[\$\\w]+(?=\\.setAlwaysOnTop\\(\\s*!0\\s*,\\s*"
	always_on_top_re+="${_QW_Q}pop-up-menu${_QW_Q}\\))"
	local index_js
	index_js=$(_resolve_anchor_file 'quick-window setAlwaysOnTop' \
		"$always_on_top_re") \
		|| return 1

	# Extract the quick window variable name from the same anchor,
	# e.g.: Li.QUICK_ENTRY),Sa.setAlwaysOnTop(!0,`pop-up-menu`)
	local quick_var
	quick_var=$(grep -oP "$always_on_top_re" "$index_js" | head -1)
	if [[ -z $quick_var ]]; then
		echo 'WARNING: Could not extract quick window variable name'
		echo '##############################################################'
		return
	fi
	echo "  Found quick window variable: $quick_var"

	local quick_var_re="${quick_var//\$/\\$}"

	# Add blur() before hide() on the quick window so that isFocused()
	# returns false after hiding (Electron Linux bug on KDE). The hide
	# call sits after || (e.g. GUARD()||VAR.hide()), so both calls must be
	# wrapped in parens to preserve short-circuit semantics. Gated to KDE
	# only: on GNOME/Ubuntu the blur() regresses quick entry (see #393),
	# and the focus-stale bug doesn't manifest there.
	#
	# The second half of this patch is retired: it rewrote
	# `FOCUS_CHECK()||MAIN.show()` on the quick-entry submit path so a
	# stale isFocused() on KDE could not skip the show (#390). From
	# 18.35363.2 upstream shows the main window unconditionally on send
	# (showMainWindowForSend -> `e.show(),e.focus()`), so the gate it
	# worked around is gone and there is no site left to patch (#997).
	local de_check='(process.env.XDG_CURRENT_DESKTOP||"")'
	de_check+='.toLowerCase().includes("kde")'
	local hide_re="\\|\\|\\s*${quick_var_re}\\.hide\\(\\)"
	# Exactly one site, patched or not. A second match (a copy of the
	# helper elsewhere in the chunk, or the same bytes inside a comment)
	# leaves no way to tell which one is the quick window's, so stop
	# instead of letting sed pick. Through 18.35363.2 the rewrite was
	# global and edited every copy. Counting the patched form too means a
	# re-run on a bundle with one patched and one unpatched site fails
	# instead of reporting "already patched".
	local patched_re="(?<![\\w\$])${quick_var_re}\\.blur\\(\\),"
	patched_re+="${quick_var_re}\\.hide\\(\\)"
	local hide_count patched_count
	hide_count=$(grep -oP "$hide_re" "$index_js" | wc -l)
	patched_count=$(grep -oP "$patched_re" "$index_js" | wc -l)
	if ((hide_count == 0 && patched_count == 1)); then
		echo '  Quick window blur already patched'
		echo '##############################################################'
		return 0
	fi
	if ((hide_count != 1 || patched_count != 0)); then
		echo "ERROR: expected exactly 1 quick window hide() site" \
			"(${quick_var}), found $hide_count unpatched and" \
			"$patched_count patched — re-derive the anchor in" \
			'scripts/patches/quick-window.sh before shipping.' >&2
		return 1
	fi
	sed -i -E \
		"s/\|\|\s*${quick_var_re}\.hide\(\)/||(${de_check}?(${quick_var}.blur(),${quick_var}.hide()):${quick_var}.hide())/" \
		"$index_js"
	echo '  Added KDE-gated blur() before hide() on quick window'
	echo 'Quick window patch applied'
	echo '##############################################################'
}
