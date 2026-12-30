# shellcheck shell=bash
#===============================================================================
# Doctor Diagnostics
#
# Sourced by: scripts/launcher-common.sh (which is in turn sourced by the
# per-package launcher scripts — deb, rpm, AppImage, Nix).
#
# Provides: run_doctor (the `claude-desktop-unofficial --doctor` entry
# point) plus its
# internal helpers. Self-contained except for the WM_CLASS constant defined
# at the top of launcher-common.sh (substituted at build time), which the
# live-UI fingerprint in the orphaned-daemon check reads at runtime.
#
# To add a new check: define an internal function `_check_<name>`, call it
# from run_doctor in the appropriate section, use _pass / _fail / _warn /
# _info to print results. _fail increments _doctor_failures (local to
# run_doctor) which becomes the exit status.
#===============================================================================

# Color helpers (disabled when stdout is not a terminal)
_doctor_colors() {
	if [[ -t 1 ]]; then
		_green='\033[0;32m'
		_red='\033[0;31m'
		_yellow='\033[0;33m'
		_bold='\033[1m'
		_reset='\033[0m'
	else
		_green='' _red='' _yellow='' _bold='' _reset=''
	fi
}

# Return the distro ID from /etc/os-release
_cowork_distro_id() {
	local id='unknown'
	if [[ -f /etc/os-release ]]; then
		local line
		while IFS= read -r line; do
			if [[ $line == ID=* ]]; then
				id="${line#ID=}"
				id="${id//\"/}"
				break
			fi
		done < /etc/os-release
	fi
	printf '%s' "$id"
}

# Return a distro-specific install command for a cowork tool
# Usage: _cowork_pkg_hint <distro_id> <tool_name>
_cowork_pkg_hint() {
	local distro="$1"
	local tool="$2"
	local pkg_cmd

	# Determine package manager command
	case "$distro" in
		debian|ubuntu) pkg_cmd='sudo apt install' ;;
		fedora|rhel|centos|almalinux|rocky)
			pkg_cmd='sudo dnf install' ;;
		arch)          pkg_cmd='sudo pacman -S' ;;
		*)
			printf '%s' "Install $tool using your package manager"
			return
			;;
	esac

	# Map tool name to distro-specific package(s)
	local pkg
	case "$tool" in
		qemu)
			case "$distro" in
				debian|ubuntu) pkg='qemu-system-x86 qemu-utils' ;;
				fedora)        pkg='qemu-kvm qemu-img' ;;
				# EL ships qemu only as /usr/libexec/qemu-kvm;
				# the launcher exposes it on PATH (#884).
				rhel|centos|almalinux|rocky) pkg='qemu-kvm' ;;
				arch)          pkg='qemu-full' ;;
			esac
			;;
		ibus-gtk3)
			# Arch ships the GTK3 immodule as part of the main ibus
			# package; Debian/Ubuntu and Fedora split it out.
			case "$distro" in
				arch) pkg='ibus' ;;
				*)    pkg='ibus-gtk3' ;;
			esac
			;;
		*) pkg="$tool" ;;
	esac

	printf '%s' "$pkg_cmd $pkg"
}

# Return 0 if the named package is installed, 1 otherwise. Returns 2
# (treated as "unknown") when no recognized package manager is
# available — callers should not warn in that case to avoid false
# positives on unsupported distros.
_pkg_installed() {
	local distro="$1"
	local pkg="$2"
	case "$distro" in
		debian|ubuntu)
			command -v dpkg-query &>/dev/null || return 2
			dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null \
				| grep -q 'install ok installed'
			;;
		fedora)
			command -v rpm &>/dev/null || return 2
			rpm -q "$pkg" &>/dev/null
			;;
		arch)
			command -v pacman &>/dev/null || return 2
			pacman -Q "$pkg" &>/dev/null
			;;
		*) return 2 ;;
	esac
}

# Diagnose IBus / GTK input-method misconfigurations that break
# keyboard input in the chat (#550). Surfaces:
#   - CLAUDE_GTK_IM_MODULE override visibility (informational)
#   - XWayland-with-IBus routing note: on a Wayland session Electron
#     defaults to XWayland (the conservative rendering path), which
#     forces the IBus path through XIM — a known weak link for some
#     IMEs. Native Wayland keeps the global hotkey on GNOME/KDE via
#     the GlobalShortcuts portal (#690); only wlroots loses it.
#   - ibus-gtk3 package missing when GTK_IM_MODULE=ibus
#   - GTK immodules cache stale: active module not listed by
#     gtk-query-immodules-3.0 (--update-cache fixes it)
#
# Usage: _doctor_check_im_modules <distro_id>
_doctor_check_im_modules() {
	local distro="$1"
	local active_im="${CLAUDE_GTK_IM_MODULE:-${GTK_IM_MODULE:-}}"

	if [[ -n ${CLAUDE_GTK_IM_MODULE:-} ]]; then
		_info "CLAUDE_GTK_IM_MODULE=$CLAUDE_GTK_IM_MODULE" \
			"(overrides GTK_IM_MODULE for Electron)"
	fi

	if [[ ${XDG_SESSION_TYPE:-} == 'wayland' \
		&& -z ${CLAUDE_USE_WAYLAND:-} ]]; then
		_info \
			'IME note: Wayland session, Electron via XWayland —' \
			'IBus path goes through XIM (lossy for some IMEs).'
		_info \
			'Tip: CLAUDE_USE_WAYLAND=1 enables native Wayland IME' \
			'(global hotkey via portal on GNOME/KDE; lost on wlroots).'
	fi

	# Nothing further to check without an active IM module.
	[[ -n $active_im ]] || return 0

	# ibus-gtk3 package check — only when the active module is ibus.
	# rc=1 means definitely missing (warn); rc=2 means unsupported
	# distro / no package manager (skip silently to avoid false
	# negatives). On warn, return early — `apt install` refreshes
	# the immodules cache, so the cache check below would be noise.
	if [[ $active_im == 'ibus' ]]; then
		_pkg_installed "$distro" ibus-gtk3
		case $? in
			1)
				_warn \
					"GTK_IM_MODULE=ibus but ibus-gtk3 is not installed"
				_info "Fix: $(_cowork_pkg_hint "$distro" ibus-gtk3)"
				return 0
				;;
		esac
	fi

	# GTK immodules cache check. gtk-query-immodules-3.0 ships with
	# libgtk-3-bin (Debian/Ubuntu) / gtk3 (Fedora/Arch); absence
	# means GTK 3 isn't in use — skip silently rather than warn.
	command -v gtk-query-immodules-3.0 &>/dev/null || return 0

	if ! gtk-query-immodules-3.0 2>/dev/null \
		| grep -q "\"$active_im\""; then
		_warn \
			"GTK immodules: '$active_im' not listed by" \
			"gtk-query-immodules-3.0 (cache may be stale)"
		_info \
			'Fix: sudo gtk-query-immodules-3.0 --update-cache'
	fi
}

# Read the version string from the version file beside an Electron binary.
# Prints the raw version string, or nothing if unavailable.
_electron_version() {
	local version_file
	version_file="$(dirname "$1")/version"
	[[ -r $version_file ]] && printf '%s' "$(< "$version_file")"
}

_pass() { echo -e "${_green}[PASS]${_reset} $*"; }
_fail() {
	echo -e "${_red}[FAIL]${_reset} $*"
	_doctor_failures=$((_doctor_failures + 1))
}
_warn() { echo -e "${_yellow}[WARN]${_reset} $*"; }
_info() { echo -e "       $*"; }

# Locate the virtiofsd binary anywhere a distro puts it. Distros
# install it at different off-PATH locations:
#   - Debian/Ubuntu: /usr/libexec/virtiofsd (qemu-system-common)
#   - Fedora/RHEL:   /usr/libexec/virtiofsd
#   - Older Debian:  /usr/lib/qemu/virtiofsd
#   - Arch/Manjaro:  /usr/lib/virtiofsd
#
# `command -v virtiofsd` alone produces a false negative on any of
# the above. Search PATH first, then the well-known fallback paths.
#
# NOTE: this is deliberately BROADER than the official client's own
# probe, which checks only /usr/libexec and /usr/bin plus its bundled
# copy (see _check_cowork_virtiofsd). A hit here does NOT mean the
# client will find it — _check_cowork_virtiofsd uses this helper only
# to explain a "found somewhere the client won't look" mismatch.
#
# Prints the discovered path on stdout; returns 0 on hit, 1 on miss.
# Fallback paths are overridable via _COWORK_VFSD_PATHS
# (colon-separated) so tests can point at a stub directory. The
# namespaced prefix signals "internal test hook — not a user knob".
# Shared with the VM daemon (cowork-vm-service.js) so doctor's
# diagnosis and the daemon's actual probe stay in lock-step.
_find_virtiofsd() {
	local bin
	bin=$(command -v virtiofsd 2>/dev/null)
	if [[ -n $bin ]]; then
		printf '%s' "$bin"
		return 0
	fi

	local fallback_paths="${_COWORK_VFSD_PATHS:-}"
	if [[ -z $fallback_paths ]]; then
		fallback_paths='/usr/libexec/virtiofsd'
		fallback_paths+=':/usr/lib/qemu/virtiofsd'
		fallback_paths+=':/usr/lib/virtiofsd'
	fi

	local fallback
	local IFS=:
	for fallback in $fallback_paths; do
		if [[ -x $fallback ]]; then
			printf '%s' "$fallback"
			return 0
		fi
	done
	return 1
}

# Check custom bwrap mount configuration and report findings
_doctor_check_bwrap_mounts() {
	local config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/Claude"
	local config_file="$config_dir/claude_desktop_linux_config.json"

	[[ -f $config_file ]] || return 0

	local parser=''
	if command -v python3 &>/dev/null; then
		parser='python3'
	elif command -v node &>/dev/null; then
		parser='node'
	else
		return 0
	fi

	local mounts_json=''
	if [[ $parser == 'python3' ]]; then
		mounts_json=$(python3 -I - "$config_file" 2>/dev/null <<'PYEOF'
import json, sys
try:
    with open(sys.argv[1]) as f:
        cfg = json.load(f)
    mounts = cfg.get('preferences', {}).get('coworkBwrapMounts', {})
    if mounts:
        print(json.dumps(mounts))
except Exception:
    pass
PYEOF
)
	else
		mounts_json=$(node - "$config_file" 2>/dev/null <<'JSEOF'
try {
    const fs = require('fs');
    const cfg = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
    const m = (cfg.preferences || {}).coworkBwrapMounts || {};
    if (Object.keys(m).length > 0)
        process.stdout.write(JSON.stringify(m));
} catch (_) {}
JSEOF
)
	fi

	if [[ -z $mounts_json ]]; then
		_info 'Bwrap mounts: default (no custom configuration)'
		return 0
	fi

	_info 'Bwrap custom mount configuration detected:'

	local parsed_output=''
	if [[ $parser == 'python3' ]]; then
		parsed_output=$(python3 -I - "$mounts_json" 2>/dev/null <<'PYEOF'
import json, sys
def fmt(p):
    if isinstance(p, str):
        return p
    if isinstance(p, dict) and isinstance(p.get('src'), str) \
            and isinstance(p.get('dst'), str):
        return p['src'] + ' -> ' + p['dst']
    return None
m = json.loads(sys.argv[1])
for p in m.get('additionalROBinds', []):
    s = fmt(p)
    if s is not None:
        print(s)
print('---')
for p in m.get('additionalBinds', []):
    s = fmt(p)
    if s is not None:
        print(s)
print('---')
for p in m.get('disabledDefaultBinds', []):
    if isinstance(p, str):
        print(p)
PYEOF
)
	else
		parsed_output=$(node - "$mounts_json" 2>/dev/null <<'JSEOF'
function fmt(p) {
    if (typeof p === 'string') return p;
    if (p && typeof p === 'object'
        && typeof p.src === 'string' && typeof p.dst === 'string') {
        return p.src + ' -> ' + p.dst;
    }
    return null;
}
const m = JSON.parse(process.argv[1]);
(m.additionalROBinds || []).forEach(p => {
    const s = fmt(p);
    if (s !== null) console.log(s);
});
console.log('---');
(m.additionalBinds || []).forEach(p => {
    const s = fmt(p);
    if (s !== null) console.log(s);
});
console.log('---');
(m.disabledDefaultBinds || []).forEach(p => {
    if (typeof p === 'string') console.log(p);
});
JSEOF
)
	fi

	local ro_binds='' rw_binds='' disabled_binds=''
	local section=0
	while IFS= read -r line; do
		if [[ $line == '---' ]]; then
			((section++))
			continue
		fi
		case $section in
			0) ro_binds+="${line}"$'\n' ;;
			1) rw_binds+="${line}"$'\n' ;;
			2) disabled_binds+="${line}"$'\n' ;;
		esac
	done <<< "$parsed_output"
	ro_binds=${ro_binds%$'\n'}
	rw_binds=${rw_binds%$'\n'}
	disabled_binds=${disabled_binds%$'\n'}

	if [[ -n $ro_binds ]]; then
		_info '  Read-only mounts:'
		while IFS= read -r bind_path; do
			_info "    - $bind_path"
		done <<< "$ro_binds"
	fi

	if [[ -n $rw_binds ]]; then
		_info '  Read-write mounts:'
		while IFS= read -r bind_path; do
			_info "    - $bind_path"
		done <<< "$rw_binds"
	fi

	# Warn when an additional mount's dst lands on a default RO mount.
	# bwrap honors the later mount, so this silently replaces a system
	# path inside the sandbox. Only the {src, dst} form can trigger this
	# (string form mounts src=dst, and additionalBinds requires src under
	# $HOME, which never overlaps the default RO set).
	local shadow_input=''
	[[ -n $ro_binds ]] && shadow_input+="${ro_binds}"$'\n'
	[[ -n $rw_binds ]] && shadow_input+="${rw_binds}"$'\n'
	shadow_input=${shadow_input%$'\n'}
	local shadow_line shadow_dst
	if [[ -n $shadow_input ]]; then
		while IFS= read -r shadow_line; do
			[[ $shadow_line == *' -> '* ]] || continue
			shadow_dst=${shadow_line##* -> }
			# Long alternation pattern (STYLEGUIDE 80-col exception)
			case $shadow_dst in
				/usr|/usr/*|/etc|/etc/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*)
					_warn \
						"Mount dst '${shadow_dst}' shadows a default sandbox mount" \
						'(may break system tools inside the sandbox)'
					;;
			esac
		done <<< "$shadow_input"
	fi

	local critical_warned=false
	if [[ -n $disabled_binds ]]; then
		while IFS= read -r bind_path; do
			case "$bind_path" in
				/usr|/etc)
					_warn \
						"Disabled default mount: $bind_path" \
						'(may break system tools!)'
					critical_warned=true
					;;
				*)
					_info "  Disabled default mount: $bind_path"
					;;
			esac
		done <<< "$disabled_binds"
		if [[ $critical_warned == true ]]; then
			_info \
				'  Disabling /usr or /etc may cause commands' \
				'to fail inside the sandbox.'
			_info \
				'  Restart the daemon after config changes:' \
				'pkill -f cowork-vm-service'
		fi
	fi

	if [[ $critical_warned != true ]]; then
		_info \
			'  Note: Restart daemon for config changes:' \
			'pkill -f cowork-vm-service'
	fi
}

# Diagnose short-filename-limit filesystems that break cowork session
# initialization. Claude Code creates a per-session directory under
# ~/.claude/projects/ whose name is the sanitized host CWD — for cowork
# sessions that flattens to ~180 chars (the host CWD is the deeply
# nested outputs dir under ~/.config/Claude/local-agent-mode-sessions/
# <accountId>/<orgId>/local_<uuid>/outputs). On filesystems with a
# short NAME_MAX — eCryptfs caps at 143 due to filename-encryption
# overhead — that mkdir fails with ENAMETOOLONG and the session never
# starts. Standard fs (ext4/btrfs/xfs/zfs) cap at 255 and are fine. See
# #590.
_doctor_check_filename_limit() {
	# Walk up from ~/.claude/projects to the first dir that exists so
	# getconf has something to query on a fresh install where the tree
	# hasn't been created yet. $HOME is the floor — stop there rather
	# than crossing into /.
	local probe_dir="$HOME/.claude/projects"
	while [[ ! -d $probe_dir ]]; do
		probe_dir=$(dirname "$probe_dir")
		[[ $probe_dir == "$HOME" || $probe_dir == / ]] && break
	done
	[[ -d $probe_dir ]] || return 0

	local name_max
	name_max=$(getconf NAME_MAX "$probe_dir" 2>/dev/null) || return 0
	[[ $name_max =~ ^[0-9]+$ ]] || return 0
	# Force base 10 so a leading zero can't trip octal arithmetic.
	name_max=$((10#$name_max))

	((name_max >= 200)) && return 0

	_warn "Filename limit: NAME_MAX=$name_max on $probe_dir (< 200)"
	_info \
		'Cowork sessions create project-dir names up to ~180 chars' \
		'under ~/.claude/projects/; short limits cause ENAMETOOLONG'
	_info 'when Claude Code initializes a session inside cowork (#590).'

	local fs_type
	fs_type=$(df --output=fstype "$probe_dir" 2>/dev/null \
		| awk 'NR==2 {print $1}')
	if [[ $fs_type == 'ecryptfs' ]]; then
		_info \
			'Detected eCryptfs (legacy Ubuntu/Mint encrypted home,' \
			'NAME_MAX=143 due to filename-encryption overhead).'
		_info \
			'Workaround: move ~/.config/Claude onto a separate' \
			'LUKS-encrypted ext4 volume (NAME_MAX=255) and symlink it'
		_info \
			'back. See docs/troubleshooting.md "Cowork: ENAMETOOLONG' \
			'on encrypted home (eCryptfs)" for the worked steps.'
	fi
}

# Surface a warning when systemd-coredump shows N+ recent Claude
# Desktop crashes. The most common cause on Linux is the GPU process
# FATAL exhaustion tracked in #583 — workaround for affected users is
# the upstream Settings → disable hardware acceleration toggle, or
# CLAUDE_DISABLE_GPU=1 in the environment for headless persistence.
#
# Arguments: $1 = electron path (e.g.,
#   /usr/lib/claude-desktop-unofficial/claude-desktop)
#   Used to narrow the count to this package's binary when possible;
#   falls back to every claude-desktop-named crash when the path
#   doesn't match (e.g., AppImage mount paths are transient).
_doctor_check_recent_crashes() {
	local electron_path="${1:-}"
	command -v coredumpctl &>/dev/null || return 0

	# A bare non-path match is a COMM match. The official ELF we ship
	# since v3.0.0 is named claude-desktop, so that is the comm of the
	# main process and of every GPU/renderer child (they re-exec the
	# same binary). 2.x shipped a binary named `electron`, and this
	# probe matched that until #861: on every 3.x install it was
	# silent, whatever the crash count.
	local listing total_count path_count
	listing=$(coredumpctl list claude-desktop \
		--since='7 days ago' --no-pager 2>/dev/null) || return 0
	[[ -n $listing ]] || return 0

	# Drop the header line; count remaining entries.
	# Assumes the per-COMM filter excludes `-- Reboot --` separator
	# rows from the listing (true on systemd as of writing). The
	# path-matched branch below uses index($0, p) so it's unaffected
	# even if that ever changes; revisit this total-count branch if a
	# future systemd version starts leaking reboot markers into
	# per-COMM listings.
	total_count=$(awk 'NR>1 && NF>0' <<< "$listing" | wc -l)
	((total_count == 0)) && return 0

	if [[ -n $electron_path ]]; then
		path_count=$(awk -v p="$electron_path" \
			'NR>1 && index($0, p)' <<< "$listing" | wc -l)
	else
		path_count=0
	fi

	# Use the path-matched count when available; else the unfiltered
	# count with a footnote so the user knows it may include the
	# official claude-desktop package or another install of ours.
	local count footnote=''
	if ((path_count > 0)); then
		count=$path_count
	else
		count=$total_count
		footnote=' (some entries may be from another Claude Desktop install)'
	fi

	# Threshold tuned against the #583 repro (~10 crashes over 7 days
	# on the affected laptop); a noisy session typically clears 3 in a
	# week, so 3 is the floor for "worth surfacing the workaround".
	if ((count >= 3)); then
		_warn "Recent Claude Desktop crashes: $count in last 7 days$footnote"
		_info \
			'Most common cause: Chromium GPU process FATAL (#583).' \
			'Try one of:'
		_info '  Settings → toggle hardware acceleration off → restart'
		_info '  or set CLAUDE_DISABLE_GPU=1 in the environment'
		_info \
			'Tracking:' \
			'https://github.com/aaddrick/claude-desktop-debian/issues/583'
	elif ((count > 0)); then
		_info "Recent Claude Desktop crashes: $count in last 7 days$footnote"
	fi
}

# Report how the Chromium password-store backend is selected.
#
# Since the v3.0.0 rebase the launcher no longer probes for a keyring:
# the official build's os_crypt autodetection owns that decision (and
# deliberately declines weak persistence on some sessions). The only
# knob is CLAUDE_PASSWORD_STORE, the documented escape hatch. There is
# nothing to probe, so this is informational only — no PASS/FAIL.
_doctor_check_password_store() {
	if [[ -n ${CLAUDE_PASSWORD_STORE:-} ]]; then
		_info "Password store: forced to $CLAUDE_PASSWORD_STORE" \
			'(overrides upstream autodetection)'
	else
		_info 'Password store: upstream os_crypt autodetect (default)'
	fi
}

# Report which Linux tray PNG selection mode a launch would use (#604).
# Informational only — no PASS/FAIL. Runs the launcher's own
# setup_tray_icon_env for the auto-detect verdict so doctor and launch
# can't drift (same predicate-parity rule as the #781 poll fix).
# Guarded like load_launcher_config: a standalone `source doctor.sh`
# (doctor.bats) has no launcher-common.sh in scope.
_doctor_check_tray_icon() {
	if [[ -n ${CLAUDE_TRAY_USE_DARK_ICON:-} ]]; then
		if [[ $CLAUDE_TRAY_USE_DARK_ICON == 0 \
			|| $CLAUDE_TRAY_USE_DARK_ICON == 1 ]]; then
			_info "Tray icon: CLAUDE_TRAY_USE_DARK_ICON=$CLAUDE_TRAY_USE_DARK_ICON" \
				'(preset; overrides Cinnamon auto-detect)'
		else
			_warn "Tray icon: CLAUDE_TRAY_USE_DARK_ICON=$CLAUDE_TRAY_USE_DARK_ICON" \
				'is not 0/1 — the app ignores it, and it suppresses' \
				'Cinnamon auto-detect'
		fi
		return 0
	fi
	declare -F setup_tray_icon_env > /dev/null || return 0
	setup_tray_icon_env
	if [[ -n ${CLAUDE_TRAY_USE_DARK_ICON:-} ]]; then
		_info 'Tray icon: Cinnamon dark panel auto-detected' \
			'(CLAUDE_TRAY_USE_DARK_ICON=1, TrayIconLinux-Dark.png)'
	else
		_info 'Tray icon: upstream selection (no override)'
	fi
}

# Desktop entry. deb/rpm install /usr/share/applications/<package>.desktop.
# The community Homebrew tap (#972) links the AppImage's entry, under its
# component id, into <prefix>/share/applications instead; the keg is
# recognised from the electron path, which AppRun resolves into
# <prefix>/Cellar/claude-desktop-unofficial/<version>/. That entry only
# reaches app menus when <prefix>/share is in XDG_DATA_DIRS, which
# `brew shellenv` does not set, so say so.
# $1 = electron path, as passed to run_doctor
# _DOCTOR_DESKTOP_FILE overrides the deb/rpm path (tests).
_doctor_check_desktop_entry() {
	local electron_path=${1:-}
	local desktop_file=${_DOCTOR_DESKTOP_FILE:-/usr/share/applications/claude-desktop-unofficial.desktop}
	local keg_marker='/Cellar/claude-desktop-unofficial/'
	if [[ -f $desktop_file ]]; then
		_pass "Desktop entry: $desktop_file"
		return 0
	fi
	if [[ $electron_path != *"$keg_marker"* ]]; then
		_warn 'Desktop entry not found (expected for AppImage installs)'
		return 0
	fi

	local share="${electron_path%%"$keg_marker"*}/share"
	desktop_file="$share/applications/io.github.aaddrick.claude-desktop-debian.desktop"
	if [[ ! -f $desktop_file ]]; then
		_warn "Desktop entry not found in $share/applications (Homebrew install)"
		_info 'Fix: brew reinstall claude-desktop-unofficial'
		return 0
	fi
	_pass "Desktop entry: $desktop_file (Homebrew)"
	# The XDG Base Directory default applies when the variable is unset.
	local dirs=":${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:"
	if [[ $dirs != *":$share:"* && $dirs != *":$share/:"* ]]; then
		_warn "Desktop entry: $share is not in XDG_DATA_DIRS, so app menus" \
			"won't list Claude"
		_info "Fix: add XDG_DATA_DIRS=\${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:$share"
		_info '     to ~/.config/environment.d/homebrew.conf, then log out and back in'
	fi
}

# FM-1: the official app's "Send to Claude" / "Open in Claude Code"
# file-manager entries. PASS only when every entry's command exists and
# is not an AppImage mount (gone once that app quits), and when a menu
# icon named $FILE_MANAGER_ICON is installed. Guarded like
# _doctor_check_tray_icon: the helpers live in launcher-common.sh.
_doctor_check_file_manager_entries() {
	declare -F _file_manager_entries > /dev/null || return 0
	local entry target gone='' mounted=false have_menu=false icon
	local n_gone=0
	local -a entries

	mapfile -t entries < <(_file_manager_entries)
	if ((${#entries[@]} == 0)); then
		_info 'File-manager entries: none (the app writes them' \
			'once it has run)'
		return 0
	fi

	for entry in "${entries[@]}"; do
		[[ $entry == *.desktop ]] && have_menu=true
		target=$(_file_manager_entry_exec "$entry") || continue
		if [[ ! -e $target ]]; then
			((n_gone++))
			gone="$target"
		elif [[ $target == */.mount_*/* ]]; then
			mounted=true
		fi
	done

	if ((n_gone)); then
		_warn "File-manager entries: $n_gone of ${#entries[@]} run" \
			"$gone, which no longer exists"
		_info 'Send to Claude and Open in Claude Code do nothing' \
			'until they are repointed'
		_info 'Fix: start and quit Claude through the launcher once;' \
			'it repoints them on exit (FM-1)'
	elif [[ $mounted == true ]]; then
		_info 'File-manager entries: point at the running AppImage' \
			'mount; the launcher repoints them when the app quits'
	else
		_pass "File-manager entries: ${#entries[@]} (Send to Claude," \
			'Open in Claude Code)'
	fi

	[[ $have_menu == true ]] || return 0
	if icon=$(_file_manager_system_icon); then
		_pass "File-manager menu icon: $icon"
	elif icon=$(_file_manager_user_icon) && [[ -f $icon ]]; then
		_pass "File-manager menu icon: $icon"
	else
		_warn "File-manager menu icon: no \"$FILE_MANAGER_ICON\" icon" \
			'installed, so the menus show no logo'
		_info 'Fix: start and quit Claude through the launcher once' \
			'(FM-1)'
	fi
}

# Return whether a session secret backend usable by Chromium's
# os_crypt (Secret Service or KWallet) is reachable — running or
# D-Bus-activatable. Prints the matched bus name on stdout.
# Exit 0 = reachable, 1 = provably absent, 2 = unprobeable (no
# session bus or no D-Bus tooling). Overridable via
# _DOCTOR_SECRET_BACKEND=present|absent for tests (same
# internal-hook convention as _DOCTOR_KVM_DEV).
_secret_backend_reachable() {
	case "${_DOCTOR_SECRET_BACKEND:-}" in
		present)
			echo 'org.freedesktop.secrets'
			return 0
			;;
		absent)
			return 1
			;;
	esac

	local bus_sock="${XDG_RUNTIME_DIR:-/nonexistent}/bus"
	if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} && ! -S $bus_sock ]]; then
		return 2
	fi

	local names=''
	if command -v busctl &>/dev/null; then
		# The default listing includes activatable names, so a
		# keyring daemon that starts on demand still counts.
		names=$(busctl --user --no-pager --no-legend list \
			2>/dev/null)
	elif command -v gdbus &>/dev/null; then
		local method
		for method in ListNames ListActivatableNames; do
			names+=$(gdbus call --session \
				--dest org.freedesktop.DBus \
				--object-path /org/freedesktop/DBus \
				--method "org.freedesktop.DBus.$method" \
				2>/dev/null)
		done
	else
		return 2
	fi
	[[ -n $names ]] || return 2

	local name
	for name in org.freedesktop.secrets \
		org.kde.kwalletd6 org.kde.kwalletd5; do
		if [[ $names == *"$name"* ]]; then
			echo "$name"
			return 0
		fi
	done
	return 1
}

# Advisory follow-on to the password-store report: when no secret
# backend is reachable, the official build's os_crypt autodetect
# falls back to the plaintext 'basic' backend and the login token
# persists unencrypted at rest under ~/.config/Claude. Login still
# works (live-verified on keyring-less wlroots/i3 sessions) — this
# is a data-at-rest advisory, never a FAIL.
_doctor_check_keyring_persistence() {
	local forced="${CLAUDE_PASSWORD_STORE:-}"
	if [[ -n $forced && $forced != 'basic' ]]; then
		# A real backend was forced; nothing to probe.
		return 0
	fi
	if [[ $forced == 'basic' ]]; then
		_warn 'Keyring: CLAUDE_PASSWORD_STORE=basic —' \
			'login token stored unencrypted at rest'
		return 0
	fi

	local backend rc
	backend=$(_secret_backend_reachable)
	rc=$?
	case $rc in
		0)
			_pass "Keyring: $backend reachable for" \
				'credential encryption'
			;;
		1)
			_warn 'Keyring: no Secret Service or KWallet' \
				'on the session bus'
			_info 'Login still works, but the token' \
				"persists via Chromium's plaintext" \
				"'basic' backend"
			_info '(unencrypted at rest under' \
				"${XDG_CONFIG_HOME:-$HOME/.config}/Claude)."
			_info 'Fix: install/enable a keyring' \
				'(gnome-keyring or kwalletd), or ignore' \
				'if acceptable for this machine.'
			;;
		*)
			_info 'Keyring: unable to probe the session bus' \
				'(no busctl/gdbus or no session bus)'
			;;
	esac
}

# Report whether the app can keep its device key in the TPM (#913).
# Arguments: $1 = config directory to check.
#
# Current official builds create a TPM-backed key under
# <config>/device-keys at sign-in when the user can open the TPM
# resource manager, and register as a keyless device otherwise. Most
# distros ship /dev/tpmrm0 as root:tss 0660 with no desktop user in
# the group, so a host with a TPM still comes up keyless. Keyless is a
# supported upstream mode, so this is informational only — no
# PASS/FAIL. The device path is overridable via _DOCTOR_TPM_DEV for
# tests (same internal-hook convention as _DOCTOR_KVM_DEV).
_doctor_check_device_key() {
	local config_dir="$1"
	local tpm_dev="${_DOCTOR_TPM_DEV:-/dev/tpmrm0}"

	if [[ ! -e $tpm_dev ]]; then
		_info "Device key: no TPM at $tpm_dev" \
			'(the app registers as a keyless device)'
		return 0
	fi

	if [[ ! -r $tpm_dev || ! -w $tpm_dev ]]; then
		local group
		group=$(stat -c '%G' "$tpm_dev" 2>/dev/null) || true
		_info "Device key: $tpm_dev exists but this user cannot" \
			'open it (the app registers as a keyless device)'
		# Never suggest joining root's group: only name a
		# dedicated TPM group.
		case $group in
			'' | root | UNKNOWN) ;;
			*)
				_info 'To let the app keep its device key in' \
					'the TPM: sudo usermod -aG' \
					"$group \$USER,"
				_info 'then reboot (a re-login can keep the' \
					'old groups) and sign in to Claude' \
					'again.'
				;;
		esac
		return 0
	fi

	local key has_key=false
	for key in "$config_dir"/device-keys/*.tpm2; do
		if [[ -e $key ]]; then
			has_key=true
			break
		fi
	done
	if [[ $has_key == true ]]; then
		_info 'Device key: TPM-backed key present' \
			"($config_dir/device-keys)"
	else
		_info "Device key: $tpm_dev is accessible; the app" \
			'creates its key at the next fresh sign-in'
	fi
}

# Report free space on the partition holding the Claude config dir.
# Arguments: $1 = config directory to check.
#
# Skips when df is unavailable or yields a non-numeric value, leaving
# an _info line so the summary never claims a pass over an unrun
# check: better a visible skip than a green PASS reporting space we
# could not read.
_doctor_check_disk_space() {
	local config_dir="$1"
	local avail
	avail=$(df -BM --output=avail "$config_dir" 2>/dev/null \
		| tail -1 | tr -d ' M') || true
	if [[ ! $avail =~ ^[0-9]+$ ]]; then
		_info 'Disk space: unable to read (df)'
		return 0
	fi
	# Force base 10: a leading zero ("0099") would otherwise make
	# (( )) parse the value as octal and error out, falling through
	# to the PASS branch.
	avail=$((10#$avail))
	if ((avail < 100)); then
		_fail "Disk space: ${avail}MB free on config partition"
		_info 'Fix: Free up disk space'
	elif ((avail < 500)); then
		_warn "Disk space: ${avail}MB free" \
			"on config partition (low)"
	else
		_pass "Disk space: ${avail}MB free"
	fi
}

# Check the Chromium single-instance SingletonLock under the Claude
# config dir. Electron writes it as a 'hostname-PID' symlink; a stale
# one (dead PID, or a PID since recycled by an unrelated process) is
# self-healed — Chromium unlinks the orphan and continues. The case
# that actually blocks startup is a non-symlink regular file
# (possible after an unclean update): ReadLink returns empty, the
# lock parse fails, and the symlink() retry hits EEXIST, so the app
# quits on the next cold launch. That case must not be
# reported as "no lock file", which was a silent false PASS.
#
# Usage: _doctor_check_singleton_lock [config_dir]
_doctor_check_singleton_lock() {
	local config_dir="${1:-${XDG_CONFIG_HOME:-$HOME/.config}/Claude}"
	local lock_file="$config_dir/SingletonLock"
	if [[ -L $lock_file ]]; then
		local lock_target lock_pid
		lock_target="$(readlink "$lock_file" 2>/dev/null)" || true
		lock_pid="${lock_target##*-}"
		if [[ $lock_pid =~ ^[0-9]+$ ]] && kill -0 "$lock_pid" 2>/dev/null; then
			# Signalable is not enough (#784): a recycled PID held
			# by any other same-user process made a stale lock PASS.
			# _pid_is_claude_desktop lives in launcher-common.sh
			# beside the other /proc/PID/exe readers. Guarded like
			# load_launcher_config: a standalone `source doctor.sh`
			# has no launcher-common.sh in scope and keeps the old
			# verdict; doctor.bats sources the real file for these
			# cases, so the guard never hides the branch from tests.
			if ! declare -F _pid_is_claude_desktop > /dev/null \
				|| _pid_is_claude_desktop "$lock_pid"; then
				_pass "SingletonLock: held by running process" \
					"(PID $lock_pid)"
			else
				_warn "SingletonLock: stale lock found" \
					"(PID $lock_pid is not a Claude" \
					'Desktop process)'
				_info "Fix: rm '$lock_file'"
			fi
		else
			_warn "SingletonLock: stale lock found" \
				"(PID $lock_pid is not running)"
			_info "Fix: rm '$lock_file'"
		fi
	elif [[ -e $lock_file ]]; then
		# WARN, not _fail, for consistency with the stale-symlink
		# precedent above — even though this case provably blocks the
		# next cold launch.
		_warn 'SingletonLock: present but not a symlink (unexpected)'
		_info "Fix: rm '$lock_file'"
	else
		_pass 'SingletonLock: no lock file (OK)'
	fi
}

# Report an orphaned cowork-vm-service daemon.
#
# cowork-vm-service.js is the bwrap fallback daemon (opt-in
# COWORK_VM_BACKEND=bwrap, patch_cowork_bwrap); it was also OUR 2.x
# VM daemon. Either way, a daemon whose parent UI is gone is orphaned
# (holding a stale socket), and the launcher reaps it on the next
# start. When the UI is alive the daemon is healthy (expected on the
# flagged path).
#
# Detection is the reaper's own predicate, _cowork_fallback_daemon_pids,
# so a process that only names the script is never reported (#882).
# The parent check is narrower than the reaper's gate: only our own UI
# (_claude_desktop_own_ui_is_alive) can have spawned the daemon. The
# official build, which never spawns it, also holds the reaper off,
# because our UI can't start while it owns the profile; the daemon is
# then still orphaned, and is reaped at our next launch after the
# official app quits (#907). Guarded like _doctor_check_tray_icon: a
# standalone `source doctor.sh` has no launcher-common.sh in scope and
# stays silent.
_doctor_check_cowork_daemon() {
	declare -F _cowork_fallback_daemon_pids > /dev/null || return 0

	local -a pids
	mapfile -t pids < <(_cowork_fallback_daemon_pids)
	[[ ${#pids[@]} -gt 0 ]] || return 0

	if _claude_desktop_own_ui_is_alive; then
		_pass 'Cowork bwrap daemon: running (parent alive)'
		return 0
	fi
	_warn 'Cowork bwrap daemon: orphaned' "(PIDs: ${pids[*]})"
	if _claude_desktop_any_main_is_alive; then
		_info 'Fix: Quit the official Claude Desktop' \
			'(the next claude-desktop-unofficial launch cleans it up)'
		return 0
	fi
	_info 'Fix: Restart Claude Desktop' \
		'(daemon will be cleaned up automatically)'
}

# Report the installed claude-desktop version from the package manager
# that actually owns the install (#711). On dual-DB hosts (e.g. a
# Fedora box with dpkg installed for deb work) a stale dpkg record
# must not shadow the live rpm install, so rpm ownership of the real
# Electron binary is probed first: `rpm -qf <path>` succeeds only when
# rpm installed the file, which a stale dpkg record can never claim.
# dpkg is consulted only when rpm does not own the path.
#
# An AppImage never asks the package managers: no package owns its
# mounted path, and the dpkg branch looks the package up by name, so
# it would report whatever deb the host happens to have installed and
# feed that to the drift check. The AppImage reports the version
# stamped into its own bundled desktop entry instead.
#
# Nix installs (no package owns the path) keep the existing not-found
# warn; hosts with no package tools stay silent.
#
# Usage: _doctor_check_pkg_version <electron_path> [package_type]
_doctor_check_pkg_version() {
	local electron_path="${1:-}"
	local package_type="${2:-deb}"
	local probe_path="$electron_path"
	local pkg_version=''

	if [[ $package_type == 'appimage' ]]; then
		_doctor_check_appimage_version "$electron_path"
		return 0
	fi

	if [[ -z $probe_path ]]; then
		# Official layout: bare ELF at the package root (no
		# node_modules/electron/dist tree anymore). Prefer our
		# renamed install (claude-desktop-unofficial, Phase 3);
		# fall back to Anthropic's official install path.
		probe_path='/usr/lib/claude-desktop-unofficial/claude-desktop'
		if [[ ! -e $probe_path ]]; then
			probe_path='/usr/lib/claude-desktop/claude-desktop'
		fi
	fi

	# rpm branch: query the file, not the package name, so the answer
	# comes from the database that owns the actual install.
	if command -v rpm &>/dev/null; then
		pkg_version=$(rpm -qf --qf '%{VERSION}-%{RELEASE}' \
			"$probe_path" 2>/dev/null) || pkg_version=''
		if [[ -n $pkg_version ]]; then
			# Record for _check_official_drift (run_doctor scopes the
			# global; see the drift check for how it is consumed).
			_installed_pkg_version="$pkg_version"
			_pass "Installed version: $pkg_version"
			return 0
		fi
	fi

	# dpkg branch: only consulted when rpm does not own the install.
	# Our deb is claude-desktop-unofficial since the Phase 3 rename;
	# plain claude-desktop is Anthropic's official package on dpkg
	# hosts and is not ours to report here.
	# Gate on install status, not just version: dpkg-query still
	# prints a version for a removed-but-not-purged package (rc /
	# config-files state), so trusting the version alone PASSes for
	# software no longer installed — the #711 false-PASS.
	if command -v dpkg-query &>/dev/null; then
		local dpkg_status
		dpkg_status=$(dpkg-query -W \
			-f='${db:Status-Status} ${Version}' \
			claude-desktop-unofficial 2>/dev/null) \
			|| dpkg_status=''
		if [[ $dpkg_status == 'installed '* ]]; then
			pkg_version="${dpkg_status#installed }"
			_installed_pkg_version="$pkg_version"
			_pass "Installed version: $pkg_version"
			return 0
		fi
	fi

	# Neither manager knows the install — AppImage or Nix. Only warn
	# when a package tool exists; with none there is nothing to say.
	if command -v rpm &>/dev/null \
		|| command -v dpkg-query &>/dev/null; then
		_warn 'claude-desktop-unofficial not found via dpkg/rpm' \
			'(AppImage?)'
	fi
}

# AppImage half of _doctor_check_pkg_version. appimage.sh stamps the
# package version into the bundled desktop entry as X-AppImage-Version
# (the same value `--version` prints), at the AppDir root next to
# usr/lib/claude-desktop/claude-desktop, which is the path AppRun hands
# run_doctor.
#
# Usage: _doctor_check_appimage_version <electron_path>
_doctor_check_appimage_version() {
	local electron_path="${1:-}"
	local appdir="${electron_path%/usr/lib/claude-desktop/claude-desktop}"
	local entry version=''

	if [[ -n $electron_path && $appdir != "$electron_path" ]]; then
		for entry in "$appdir"/*.desktop; do
			[[ -f $entry ]] || continue
			version=$(grep -m1 -oP '^X-AppImage-Version=\K\S+' \
				"$entry" 2>/dev/null) && break
		done
	fi

	if [[ -z $version ]]; then
		_info 'Installed version: unknown (AppImage desktop entry' \
			'has no X-AppImage-Version)'
		return 0
	fi
	_installed_pkg_version="$version"
	_pass "Installed version: $version (AppImage)"
}

# Best-effort drift check against Anthropic's official APT pool.
#
# doctor.sh is installed WITHOUT official-deb.sh, so the resolver is
# embedded here rather than sourced. It reuses the same RS='' Packages
# stanza parse and exact Package match as resolve_official_deb in
# scripts/setup/official-deb.sh (kept in lock-step by hand), but not its
# signature check: the result is only a version shown to the user.
# Network-optional: a missing curl, an unsupported arch, or an
# unreachable pool is an _info skip, never a failure.
#
# Reads the installed upstream version from the _installed_pkg_version
# global recorded by _doctor_check_pkg_version — the part before the
# first '-', since our packages append '-<wrapper>' to upstream's
# dotted version.
_check_official_drift() {
	if ! command -v curl &>/dev/null; then
		_info 'Version drift: skipped (curl not available)'
		return 0
	fi

	local arch
	case "$(uname -m)" in
		x86_64)  arch='amd64' ;;
		aarch64) arch='arm64' ;;
		*)
			_info 'Version drift: skipped (unsupported architecture)'
			return 0
			;;
	esac

	local base='https://downloads.claude.ai/claude-desktop/apt/stable'
	local index_url="$base/dists/stable/main/binary-${arch}/Packages"

	local newest
	newest=$(curl -fsS --max-time 8 "$index_url" 2>/dev/null | awk -v RS='' '
		{
			p = v = ""
			n = split($0, lines, "\n")
			for (i = 1; i <= n; i++) {
				if (lines[i] ~ /^Package: /) p = substr(lines[i], 10)
				else if (lines[i] ~ /^Version: /) v = substr(lines[i], 10)
			}
			if (p == "claude-desktop" && v != "") print v
		}' | sort -V | tail -1)

	# Shown to the user and compared, so only a plain dotted version.
	if [[ -n $newest && ! $newest =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
		_info 'Version drift: skipped (unexpected version in the pool index)'
		return 0
	fi

	if [[ -z $newest ]]; then
		_info 'Version drift: skipped (offline or pool unreachable)'
		return 0
	fi

	local installed="${_installed_pkg_version:-}"
	installed="${installed%%-*}"

	if [[ -z $installed ]]; then
		_info "Version drift: newest official pool version is $newest" \
			'(installed version unknown — AppImage?)'
		return 0
	fi

	if [[ $installed == "$newest" ]]; then
		_pass "Version: in sync with the official pool ($newest)"
	else
		_warn "Version drift: official pool has $newest," \
			"this install packages $installed"
		_info 'Fix: upgrade via your package manager or download the' \
			'newest release'
	fi
}

# Classify a dpkg package named claude-desktop. Since the Phase 3
# rename our package is claude-desktop-unofficial, so that name now
# identifies either Anthropic's official package (fine — just note the
# shared profile dir) or a leftover pre-rename (< 1.16000) install of
# this project (warn, with the migration hint). deb-family only;
# silent when dpkg-query is absent or nothing detectable is installed.
# The sources.list.d directory is overridable via _DOCTOR_APT_SOURCES_DIR
# so tests can point at a fixture tree.
_check_name_collision() {
	command -v dpkg-query &>/dev/null || return 0

	local sources_list='/etc/apt/sources.list'
	local sources_dir="${_DOCTOR_APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
	local pattern='downloads\.claude\.ai/claude-desktop/apt'

	# (a) Is Anthropic's official repo configured in APT's source lists?
	# grep -qs stays quiet on missing/unreadable files.
	local repo_found=false
	if grep -qs "$pattern" "$sources_list" 2>/dev/null; then
		repo_found=true
	elif [[ -d $sources_dir ]]; then
		local f
		for f in "$sources_dir"/*; do
			[[ -f $f ]] || continue
			if grep -qs "$pattern" "$f" 2>/dev/null; then
				repo_found=true
				break
			fi
		done
	fi

	# (b) Is a package named claude-desktop installed, and whose is it?
	# Gate on install status first: dpkg-query still answers
	# ${Maintainer}/${Version} for a removed-but-not-purged record
	# (config-files / rc state), which the transitional claude-desktop
	# dummy makes common post-rename — classifying that as an install
	# would warn/info about software no longer present (#711 family).
	local dpkg_status
	dpkg_status=$(dpkg-query -W -f='${db:Status-Status}' \
		claude-desktop 2>/dev/null) || dpkg_status=''
	[[ $dpkg_status == 'installed' ]] || return 0

	local maintainer version
	maintainer=$(dpkg-query -W -f='${Maintainer}' claude-desktop \
		2>/dev/null) || maintainer=''
	version=$(dpkg-query -W -f='${Version}' claude-desktop \
		2>/dev/null) || version=''
	[[ -n $maintainer || -n $version ]] || return 0

	# Anthropic's official package alongside ours: not a conflict —
	# both apps share ~/.config/Claude and its SingletonLock, so only
	# one can run at a time.
	if [[ $maintainer == *Anthropic* ]]; then
		_info "Anthropic's official claude-desktop package is also" \
			'installed. Both apps share ~/.config/Claude and its' \
			'SingletonLock, so only one can run at a time.'
		return 0
	fi

	# Pre-rename install of this project (< 1.16000, before the
	# claude-desktop-unofficial rename) still lingering in dpkg.
	if command -v dpkg &>/dev/null && [[ -n $version ]] \
		&& dpkg --compare-versions "$version" lt 1.16000; then
		_warn "Installed claude-desktop ($version) is this project's" \
			'pre-rename package'
		_info 'Migrate: sudo apt install claude-desktop-unofficial' \
			'(Conflicts/Replaces removes the old package)'
		return 0
	fi

	# Not legacy and not Anthropic by maintainer — but with their apt
	# source configured, an installed claude-desktop is theirs.
	if $repo_found; then
		_info "Anthropic's official claude-desktop package is also" \
			'installed. Both apps share ~/.config/Claude and its' \
			'SingletonLock, so only one can run at a time.'
	fi
}

# Warn about 2.x environment knobs that the v3.0.0 rebase onto the
# official build no longer honors (the patches that read them were
# deleted in Phase 2). Silent when none are set.
_check_legacy_env() {
	local var
	for var in \
		CLAUDE_TITLEBAR_STYLE \
		CLAUDE_MENU_BAR \
		CLAUDE_KEEP_AWAKE
	do
		if [[ -n ${!var:-} ]]; then
			_warn "$var is set but no longer honored since the v3.0.0" \
				'rebase onto the official build'
		fi
	done

	# LD-2: close-to-tray left with frame-fix-wrapper.js, but the
	# official build supersedes it natively — deliberately a no-op, not
	# a regression, so it gets its own pointer instead of the generic
	# warning above.
	if [[ -n ${CLAUDE_QUIT_ON_CLOSE:-} ]]; then
		_warn 'CLAUDE_QUIT_ON_CLOSE is set but no longer honored since' \
			'the v3.0.0 rebase onto the official build'
		_info 'Close behavior is now a native setting: Settings >' \
			'General > System Tray (on = close to tray, off = quit)'
	fi
}

# Org plugins left in the directory our retired org-plugins patch read.
# Until v3.3.21 the patch pointed the app at /etc/claude/org-plugins;
# upstream 18.35363.2 ships its own Linux path,
# /etc/claude-desktop/org-plugins, and the patch is gone (#1002). Nothing
# reads the old directory any more, so plugins left there disappear
# without a message. Warn once, naming every entry that has no
# counterpart of the same name in the new directory; silent otherwise.
# Dotfiles are skipped, so a stray .DS_Store never warns.
# _DOCTOR_ORG_PLUGINS_OLD / _DOCTOR_ORG_PLUGINS_NEW override the two
# paths (tests).
_doctor_check_legacy_org_plugins() {
	local old="${_DOCTOR_ORG_PLUGINS_OLD:-/etc/claude/org-plugins}"
	local new="${_DOCTOR_ORG_PLUGINS_NEW:-/etc/claude-desktop/org-plugins}"
	local entry name
	local -a stranded=()
	for entry in "$old"/*; do
		# An unmatched glob stays literal; a dangling symlink is
		# still an entry someone put there.
		[[ -e $entry || -L $entry ]] || continue
		name=${entry##*/}
		[[ -e $new/$name || -L $new/$name ]] || stranded+=("$name")
	done
	local count=${#stranded[@]}
	((count > 0)) || return 0

	local what='entries are'
	((count == 1)) && what='entry is'
	_warn "Org plugins: $count $what in $old, which the app" \
		'no longer reads'
	_info "Not in $new: ${stranded[*]}"
	_info 'Since Claude Desktop 18.35363.2 the app reads' \
		"$new instead."
	_info "Fix: sudo mkdir -p $new && sudo cp -a $old/. $new/"
	_info "     then remove $old once the plugins show up"
}

# Cowork isolation on the official client is KVM-only. Report whether
# /dev/kvm is present and read-write. The device path is overridable via
# _DOCTOR_KVM_DEV for tests (same internal-hook convention as
# _COWORK_VFSD_PATHS). Cowork absence is never a failure — the app works
# fine without it.
_check_kvm() {
	local dev="${_DOCTOR_KVM_DEV:-/dev/kvm}"
	if [[ ! -e $dev ]]; then
		_warn 'KVM: /dev/kvm not present — Cowork requires KVM'
		_info 'Enable hardware virtualization (VT-x/AMD-V) in your' \
			'BIOS/UEFI, then: sudo modprobe kvm'
		_cowork_incomplete=true
		return 0
	fi
	if [[ -r $dev && -w $dev ]]; then
		_pass 'KVM: /dev/kvm present and accessible'
	else
		_warn 'KVM: /dev/kvm present but not read-write'
		_info "Fix: sudo usermod -aG kvm $USER"
		_info '(Log out and back in for the group change to take effect)'
		_cowork_incomplete=true
	fi
}

# Cowork's guest<->host control channel rides vhost-vsock. The device
# path is overridable via _DOCTOR_VSOCK_DEV for tests.
_check_vhost_vsock() {
	local dev="${_DOCTOR_VSOCK_DEV:-/dev/vhost-vsock}"
	if [[ -e $dev ]]; then
		_pass 'vsock: /dev/vhost-vsock present'
	else
		_warn 'vsock: /dev/vhost-vsock not found'
		_info 'Fix: sudo modprobe vhost_vsock'
		_info 'Persist across reboots: echo vhost_vsock |' \
			'sudo tee /etc/modules-load.d/vhost_vsock.conf'
		_cowork_incomplete=true
	fi
}

# Check virtiofsd the way the client actually resolves it (#771/#772):
# two hardcoded system paths (read-access, like the client's R_OK
# probe), then the bundled resources/virtiofsd — which our
# virtiofsd-probe asar patch un-gates (upstream limits it to Ubuntu
# 22.x). A binary anywhere else (Arch's /usr/lib/virtiofsd, Debian's
# /usr/lib/qemu/virtiofsd, PATH) is invisible to the client, so it
# must NOT pass — that false PASS is exactly the doctor-vs-app
# disagreement reported in #771.
#
# Client-probed paths are overridable via _COWORK_VFSD_CLIENT_PATHS
# (colon-list) for tests, mirroring _COWORK_VFSD_PATHS.
#
# Usage: _check_cowork_virtiofsd <distro_id> <resources_dir>
_check_cowork_virtiofsd() {
	local distro="$1"
	local resources_dir="$2"

	local client_paths="${_COWORK_VFSD_CLIENT_PATHS:-}"
	if [[ -z $client_paths ]]; then
		client_paths='/usr/libexec/virtiofsd:/usr/bin/virtiofsd'
	fi

	local -a client_list
	IFS=: read -r -a client_list <<< "$client_paths"
	local probed vfsd=''
	for probed in "${client_list[@]}"; do
		if [[ -r $probed ]]; then
			vfsd="$probed"
			break
		fi
	done

	if [[ -n $vfsd ]]; then
		_pass "virtiofsd: $vfsd (client-probed path)"
		return
	fi

	local bundled="${resources_dir:+$resources_dir/virtiofsd}"
	if [[ -n $bundled && -x $bundled ]]; then
		_pass "virtiofsd: bundled copy ($bundled)"
		return
	fi

	# Present somewhere the client won't look?
	local elsewhere
	if elsewhere=$(_find_virtiofsd); then
		_warn "virtiofsd: found at $elsewhere, but the client only" \
			'probes /usr/libexec/virtiofsd and /usr/bin/virtiofsd'
		_info "Fix: sudo ln -s $elsewhere /usr/bin/virtiofsd"
	else
		_warn 'virtiofsd: not found'
		_info "Fix: $(_cowork_pkg_hint "$distro" virtiofsd)"
	fi
	_cowork_incomplete=true
}

# Colon-list of firmware CODE paths the (patched) client probes, in
# order, for a `uname -m` value. The x86_64 tail is what
# scripts/patches/cowork-firmware-probe.sh appends (#884); keep the
# two in step (tests/doctor.bats checks it).
#
# Usage: _cowork_fw_probe_paths <machine>
_cowork_fw_probe_paths() {
	case "$1" in
		aarch64)
			echo '/usr/share/AAVMF/AAVMF_CODE.fd'
			;;
		*)
			local paths='/usr/share/OVMF/OVMF_CODE_4M.fd'
			paths+=':/usr/share/OVMF/OVMF_CODE.fd'
			paths+=':/usr/share/edk2/x64/OVMF_CODE.4m.fd'
			paths+=':/usr/share/edk2/ovmf/OVMF_CODE.fd'
			paths+=':/usr/share/qemu/ovmf-x86_64-4m-code.bin'
			echo "$paths"
			;;
	esac
}

# Check the QEMU/KVM userspace stack Cowork drives: the arch-matched
# qemu-system binary on PATH, firmware at the paths the official client
# hardcodes, and virtiofsd at the paths the client probes (see
# _check_cowork_virtiofsd).
#
# Firmware: the official probe list is hardcoded with no env override
# (audit fact — docs/learnings/official-deb-rebase-verification.md).
# On x86_64 the cowork-firmware-probe patch appends the Arch and
# EL edk2 CODE paths and openSUSE's 4M .bin (#884), so those count
# too, after the official ones and in the patched order. Anywhere
# else (e.g. openSUSE's 2M ovmf-x86_64-code.bin) does NOT count, and
# a miss explains why. The probe list
# is overridable via _DOCTOR_OVMF_PATHS (colon-list) for tests.
#
# Usage: _check_cowork_stack <distro_id> <resources_dir>
_check_cowork_stack() {
	local distro="$1"
	local resources_dir="${2:-}"
	local qemu_bin fw_default
	case "$(uname -m)" in
		aarch64) qemu_bin='qemu-system-aarch64' ;;
		*) qemu_bin='qemu-system-x86_64' ;;
	esac
	fw_default=$(_cowork_fw_probe_paths "$(uname -m)")

	# QEMU binary — the client spawns it by PATH name. On EL 9/10 the
	# only qemu is /usr/libexec/qemu-kvm, which the launcher exposes
	# under $qemu_bin (setup_cowork_qemu_path, #884). --doctor runs
	# without the launcher's PATH, so pass only when the shim link the
	# launcher made is in place and points at qemu-kvm. Path
	# overridable via _DOCTOR_QEMU_KVM for tests.
	local qemu_kvm="${_DOCTOR_QEMU_KVM:-/usr/libexec/qemu-kvm}"
	local qemu_shim
	qemu_shim="${XDG_CACHE_HOME:-$HOME/.cache}/claude-desktop-debian/bin/$qemu_bin"
	if command -v "$qemu_bin" &>/dev/null; then
		_pass "QEMU: $qemu_bin found"
	elif [[ -x $qemu_kvm && -L $qemu_shim \
		&& $(readlink "$qemu_shim") == "$qemu_kvm" ]]; then
		_pass "QEMU: $qemu_kvm (the launcher exposes it as $qemu_bin)"
	elif [[ -x $qemu_kvm ]]; then
		_warn "QEMU: $qemu_kvm found, but $qemu_shim is missing or does not point at it"
		_info 'Fix: launch Claude Desktop once (the launcher creates the link), then re-run --doctor'
		_info "If it stays missing, check that ${qemu_shim%/*} is writable"
		_cowork_incomplete=true
	else
		_warn "QEMU: $qemu_bin not found on PATH"
		_info "Fix: $(_cowork_pkg_hint "$distro" qemu)"
		_cowork_incomplete=true
	fi

	# Firmware at the officially probed paths ONLY.
	local fw_paths="${_DOCTOR_OVMF_PATHS:-$fw_default}"
	local -a fw_list
	IFS=: read -r -a fw_list <<< "$fw_paths"
	local fw fw_found=''
	for fw in "${fw_list[@]}"; do
		if [[ -f $fw ]]; then
			fw_found="$fw"
			break
		fi
	done
	if [[ -n $fw_found ]]; then
		_pass "Firmware: $fw_found"
		# The client derives the VARS template from the CODE path it
		# found; a CODE file with no matching VARS file (e.g. a
		# pre-#884 RPM compat link on EL) breaks the pair. The last
		# swap is the one cowork-firmware-probe adds for openSUSE.
		local fw_vars="${fw_found/OVMF_CODE/OVMF_VARS}"
		fw_vars="${fw_vars/AAVMF_CODE/AAVMF_VARS}"
		fw_vars="${fw_vars/-code.bin/-vars.bin}"
		if [[ ! -f $fw_vars ]]; then
			_warn "Firmware: VARS template missing ($fw_vars)"
			_info 'The client derives it from the CODE path above.' \
				'Link the VARS file that ships with your firmware there.'
			_cowork_incomplete=true
		fi
	else
		_warn 'Firmware: none of the client-probed paths exist' \
			"($fw_paths)"
		_info 'The client hardcodes this probe list with no env' \
			'override, so firmware installed elsewhere'
		_info "(e.g. openSUSE's 2M ovmf-x86_64-code.bin) is not found —" \
			'add a compat symlink at a probed path.'
		_cowork_incomplete=true
	fi

	# virtiofsd — client-probed paths + bundled copy only.
	_check_cowork_virtiofsd "$distro" "$resources_dir"
}

# Report how this machine is registered for Cowork cloud tasks, from
# the rows the app keeps in ant-device-registry.json (#780):
#   "pk1:<fp>:<rowpk>"            a TPM-backed device key
#   "keyless:<acct>": "kl1:<id>"  a keyless device identity
#   "none:<ts>"                   no device matched at that time
# Upstream registers keyless devices since 3.6556.x and has a TPM
# backend (see _doctor_check_device_key), so a none row alone no
# longer means Linux cannot register. The app does not prune old none
# rows, so pk1 and keyless rows win over them.
#
# Diagnostic only: the state is upstream-owned, so this is INFO or
# silent. It must never _warn/_fail or flip _cowork_incomplete.
#
# The registry path is overridable via _DOCTOR_DEVICE_REGISTRY for
# tests (same internal-hook convention as _DOCTOR_KVM_DEV). A missing
# file means Cowork was never used on this profile, so stay silent.
#
# Usage: _check_device_registry <config_dir>
_check_device_registry() {
	local config_dir="$1"
	local registry
	registry="${_DOCTOR_DEVICE_REGISTRY:-$config_dir/ant-device-registry.json}"

	[[ -f $registry ]] || return 0

	if grep -q '"pk1:' "$registry" 2>/dev/null; then
		_info 'Device registry: registered (TPM-backed device key)'
		return 0
	fi

	if grep -qE '"(keyless|kl1):' "$registry" 2>/dev/null; then
		_info 'Device registry: registered (keyless device)'
		return 0
	fi

	if grep -q '"none:' "$registry" 2>/dev/null; then
		_info 'Device registry: this machine is not registered yet'
		_info '  If new Cowork cloud tasks show "Not linked to a' \
			'computer", see #780.'
	fi
}

# True when the given node binary provides fs.statfsSync — the
# capability the bwrap daemon requires (getSessionsDiskInfo reports real
# session-disk space). It landed in Node 18.15 / 16.19, so probe the
# call directly rather than compare a major: Node 18.0-18.14 has major
# 18 but not the call. Shared by the launcher (setup_cowork_bwrap_env)
# and this doctor check so both agree with the daemon's own startup
# guard (nodeHasRequiredFeatures in cowork-vm-service.js).
cowork_node_has_features() {
	local node_bin="$1"
	[[ -n $node_bin && -x $node_bin ]] || return 1
	"$node_bin" -e \
		'process.exit(typeof require("fs").statfsSync==="function"?0:1)' \
		2>/dev/null
}

# The bwrap fallback daemon needs a system Node runtime and its own
# shipped script: the official Electron binary has the RunAsNode fuse
# off, so it can't run the daemon, and the launcher hands a resolved
# node path to the patched spawn via COWORK_NODE_PATH. Verify both are
# present and the node is new enough. Consistent with the "Cowork
# absence is never a _fail" doctrine, gaps here _warn (and mark the
# section incomplete) rather than flipping the doctor exit code — the
# user opted into an optional feature. Runs only under
# COWORK_VM_BACKEND=bwrap.
#
# Usage: _doctor_check_bwrap_node <resources_dir>
_doctor_check_bwrap_node() {
	local resources_dir="$1"

	local node_bin="${COWORK_NODE_PATH:-}"
	if [[ -z $node_bin ]]; then
		node_bin=$(command -v node 2>/dev/null) \
			|| node_bin=$(command -v nodejs 2>/dev/null) || node_bin=''
	fi
	if [[ -n $node_bin && -x $node_bin ]]; then
		local nv
		nv=$("$node_bin" --version 2>/dev/null) || nv=''
		if cowork_node_has_features "$node_bin"; then
			_pass "bwrap daemon runtime: node $nv ($node_bin)"
		else
			_warn "bwrap daemon runtime: node ${nv:-?} lacks" \
				"fs.statfsSync (needs Node >= 18.15) ($node_bin)"
			_info 'Fix: install a newer Node.js (>= 18.15), or point' \
				'COWORK_NODE_PATH at one'
			_cowork_incomplete=true
		fi
	else
		_warn 'bwrap daemon runtime: no system node/nodejs on PATH'
		_info 'Fix: install Node.js' \
			'(>= 18.15, e.g. sudo apt install nodejs), or set' \
			'COWORK_NODE_PATH to a node binary'
		_cowork_incomplete=true
	fi

	# The daemon ships beside app.asar (process.resourcesPath).
	if [[ -n $resources_dir ]]; then
		if [[ -f "$resources_dir/cowork-vm-service.js" ]]; then
			_pass 'bwrap daemon: cowork-vm-service.js present'
		else
			_warn 'bwrap daemon: cowork-vm-service.js missing from' \
				"$resources_dir"
			_info 'Fix: reinstall the claude-desktop-unofficial package' \
				'(the bwrap patch may not have been active at build time)'
			_cowork_incomplete=true
		fi
	fi
}

# Load state of the deb's scoped AppArmor profile. Echoes one of:
#   loaded      the kernel's loaded set lists it (reading it needs root)
#   not-loaded  the loaded set was readable and doesn't list it
#   on-disk     the loaded set was unreadable, but the profile file exists
#   absent      neither
# The profile name must match deb.sh's /etc/apparmor.d/$package_name
# (PACKAGE_NAME in build.sh — claude-desktop-unofficial since the Phase 3
# rename; plain claude-desktop is the official package's profile,
# registered by Anthropic's own postinst). Path hooks: _DOCTOR_AA_PROFILE,
# _DOCTOR_AA_LOADED (see _doctor_check_userns_apparmor).
#
# Usage: _claude_aa_profile_state
_claude_aa_profile_state() {
	local _aa_profile="${_DOCTOR_AA_PROFILE:-}"
	[[ -n $_aa_profile ]] \
		|| _aa_profile='/etc/apparmor.d/claude-desktop-unofficial'
	local _aa_loaded="${_DOCTOR_AA_LOADED:-}"
	[[ -n $_aa_loaded ]] \
		|| _aa_loaded='/sys/kernel/security/apparmor/profiles'
	# securityfs marks this file world-readable (0444), but the kernel
	# still denies the actual read without CAP_MAC_ADMIN — so a -r test
	# passes for non-root yet the read returns nothing. Attempt the read
	# and judge by whether we actually got data, not by the mode bits.
	# Unreadable also covers an unmounted securityfs (common in
	# containers).
	local _loaded_set=''
	_loaded_set=$(cat "$_aa_loaded" 2>/dev/null)
	if [[ -n $_loaded_set ]]; then
		if printf '%s\n' "$_loaded_set" \
			| grep -q '^claude-desktop-unofficial '; then
			echo 'loaded'
		else
			echo 'not-loaded'
		fi
	elif [[ -e $_aa_profile ]]; then
		echo 'on-disk'
	else
		echo 'absent'
	fi
}

# Bwrap sandbox diagnostics for the opt-in COWORK_VM_BACKEND=bwrap path
# (patch_cowork_bwrap). Runs solely when the user sets that flag.
#
# The probe runs from the doctor's shell, outside any AppArmor profile.
# On a deb install that isn't where bwrap runs: Electron spawns the
# fallback daemon, so it and its bwrap inherit the scoped
# claude-desktop-unofficial profile, which allows user namespaces
# (#542). A user-namespace failure is INFO there while that profile is
# loaded (or on disk, when the loaded set can't be read). The AppImage
# fails the package-type gate and keeps the WARN. The rpm passes it
# (rpm.sh calls run_doctor with 'deb'), but it never installs the
# profile, so the profile check keeps it on WARN.
#
# Path hooks (test-only): _DOCTOR_BWRAP, the bwrap to probe;
# _DOCTOR_DEB_ELECTRON, the deb-installed Electron the profile pins.
#
# Usage: _doctor_check_bwrap_fallback <distro_id> [package_type]
_doctor_check_bwrap_fallback() {
	local distro="$1"
	local package_type="${2:-}"
	local _bwrap="${_DOCTOR_BWRAP:-bwrap}"

	if command -v "$_bwrap" &>/dev/null; then
		_pass 'bubblewrap: found'

		# User namespaces must be available for bwrap to create its
		# sandbox; Ubuntu 24.04+ blocks them via AppArmor (issue #351).
		local _err='' _rc=0
		_err=$("$_bwrap" --ro-bind / / true 2>&1 >/dev/null) || _rc=$?
		# Ubuntu 24.04's denial reads "setting up uid map: Permission
		# denied", hence the uid map alternative.
		local _re='(user[[:space:]_-]?namespace|uid map|apparmor|[Oo]peration not permitted|CLONE_NEW|CAP_SYS_ADMIN)'
		local _deb_electron="${_DOCTOR_DEB_ELECTRON:-}"
		[[ -n $_deb_electron ]] \
			|| _deb_electron='/usr/lib/claude-desktop-unofficial/claude-desktop'
		local _aa_state=''
		if ((_rc != 0)) && [[ $_err =~ $_re && $package_type == 'deb' \
			&& -e $_deb_electron ]]; then
			_aa_state=$(_claude_aa_profile_state)
		fi
		if ((_rc == 0)); then
			_pass 'bubblewrap: sandbox probe succeeded'
		elif [[ $_aa_state == 'loaded' || $_aa_state == 'on-disk' ]]; then
			_info "bubblewrap: shell probe failed (rc=$_rc), expected on" \
				'a .deb install'
			[[ -n $_err ]] && _info "  stderr: $_err"
			_info '  The fallback daemon runs under the' \
				'claude-desktop-unofficial AppArmor'
			_info '  profile, which allows the user namespaces bwrap needs.'
			if [[ $_aa_state == 'on-disk' ]]; then
				_info '  Re-run with sudo to confirm the profile is loaded.'
			fi
		else
			_warn "bubblewrap: sandbox probe failed (rc=$_rc)"
			[[ -n $_err ]] && _info "  stderr: $_err"
			if [[ $_err =~ $_re ]]; then
				_info \
					'  Likely cause: unprivileged user namespaces' \
					'are blocked.'
				_info \
					'  Common on Ubuntu 24.04+ where AppArmor sets' \
					'apparmor_restrict_unprivileged_userns=1'
				_info \
					'  by default. See docs/troubleshooting.md' \
					'"Cowork on Ubuntu 24.04" for the AppArmor profile fix.'
			fi
		fi
	else
		_warn 'bubblewrap: not found'
		_info "Fix: $(_cowork_pkg_hint "$distro" bubblewrap)"
	fi

	_doctor_check_bwrap_mounts
}

# User-namespace sandbox check (Ubuntu 24.04+ AppArmor). Ubuntu 24.04+
# sets apparmor_restrict_unprivileged_userns=1, which blocks the user
# namespaces Chromium's sandbox needs and crashes the app on launch
# (credentials.cc FATAL, exit 133). A scoped AppArmor profile permits
# them for Claude only. Only reports when the restriction is actually
# in force — on other distros the knob is absent and this stays silent.
#
# Path hooks (test-only; defaults are the real system locations, so
# production behavior is unchanged):
#   _DOCTOR_USERNS_PATH   the apparmor_restrict_unprivileged_userns knob
#   _DOCTOR_DEB_ELECTRON  the deb-installed Electron the profile pins
#   _DOCTOR_AA_PROFILE    the on-disk profile path
#   _DOCTOR_AA_LOADED     the kernel's loaded-profile set
#
# Usage: _doctor_check_userns_apparmor
_doctor_check_userns_apparmor() {
	local _userns_path="${_DOCTOR_USERNS_PATH:-}"
	[[ -n $_userns_path ]] \
		|| _userns_path='/proc/sys/kernel/apparmor_restrict_unprivileged_userns'
	local _userns_val=''
	[[ -r $_userns_path ]] && _userns_val=$(<"$_userns_path")
	# Gate on the deb's installed Electron, not $electron_path (the
	# invoking build's binary): the profile pins this exact path, so only
	# a deb install is confined by it. AppImage falls back to
	# --no-sandbox while the restriction is on (#884), and Nix binaries
	# live in the store — neither can hit the crash.
	local _deb_electron="${_DOCTOR_DEB_ELECTRON:-}"
	[[ -n $_deb_electron ]] \
		|| _deb_electron='/usr/lib/claude-desktop-unofficial/claude-desktop'
	if [[ $_userns_val == 1 && -e $_deb_electron ]]; then
		local _aa_profile="${_DOCTOR_AA_PROFILE:-}"
		[[ -n $_aa_profile ]] \
			|| _aa_profile='/etc/apparmor.d/claude-desktop-unofficial'
		local _aa_state
		_aa_state=$(_claude_aa_profile_state)
		if [[ $_aa_state == 'loaded' ]]; then
			_pass 'User namespaces: restricted, AppArmor profile loaded'
		elif [[ $_aa_state == 'not-loaded' ]]; then
			_warn 'User namespaces: restricted by AppArmor,' \
				'Claude profile not loaded'
			if [[ -e $_aa_profile ]]; then
				_info '  Profile is on disk but not loaded. Load it:'
				_info "  sudo apparmor_parser -r $_aa_profile"
			else
				_info '  No profile found. See docs/troubleshooting.md'
				_info '  "Claude Desktop crashes immediately on launch".'
			fi
		elif [[ $_aa_state == 'on-disk' ]]; then
			# Present on disk only — never a definitive PASS.
			if (( EUID == 0 )); then
				_info 'User namespaces: AppArmor profile present on disk' \
					'(securityfs unavailable; cannot confirm it is loaded)'
			else
				_info 'User namespaces: AppArmor profile present on disk' \
					'(re-run with sudo to confirm it is loaded)'
			fi
		else
			_warn 'User namespaces: restricted by AppArmor,' \
				'no Claude profile found'
			_info '  Unprivileged user namespaces are blocked, which'
			_info '  crashes the app on launch in X11 sessions'
			_info '  (credentials.cc FATAL). Wayland sessions run with'
			_info '  --no-sandbox and are unaffected.'
			_info '  See docs/troubleshooting.md "Claude Desktop crashes'
			_info '  immediately on launch" for the profile to install.'
		fi
	fi
}

# Report the Electron binary and its version. The version is read from
# the file next to the binary rather than launching Electron, which can
# hang (see #371). Falls back to a system `electron` on PATH; fails when
# a provided path is missing or no binary is found at all.
#
# Usage: _doctor_check_electron_binary [electron_path]
_doctor_check_electron_binary() {
	local electron_path="${1:-}"
	if [[ -n $electron_path && -x $electron_path ]]; then
		local ver
		ver=$(_electron_version "$electron_path")
		if [[ $ver =~ ^v?[0-9]+\.[0-9]+ ]]; then
			_pass "Electron: v${ver#v} ($electron_path)"
		else
			_pass "Electron: found at $electron_path"
		fi
	elif [[ -n $electron_path ]]; then
		_fail "Electron binary not found at $electron_path"
		_info 'Fix: Reinstall the claude-desktop-unofficial package'
	elif command -v electron &>/dev/null; then
		local ver
		ver=$(_electron_version "$(command -v electron)")
		_pass "Electron: ${ver:+v${ver#v} }(system)"
	else
		_fail 'Electron binary not found'
		_info 'Fix: Reinstall the claude-desktop-unofficial package'
	fi
}

# Check the chrome-sandbox helper's setuid permissions (must be 4755,
# owned by root). Official layout: chrome-sandbox sits at the package
# root beside the ELF (no node_modules/electron/dist tree anymore).
# When an electron path is provided, ONLY the chrome-sandbox beside it
# is judged — that is the binary actually running; falling back to the
# deb path would validate the wrong binary when an AppImage/Nix run
# coexists with a stale deb tree. Without an electron path, the deb
# install location is the best guess. Warns when the relevant file is
# missing — meaningful for deb/rpm/nix, where the helper is supposed to
# be installed.
#
# AppImage is exempt (#785): the staged tree carries chrome-sandbox but
# the AppImage's permission normalization drops the setuid bit, and the
# mount/extract dir is owned by the running user, so the perms check
# always failed with a `sudo chown root:root /tmp/.mount_.../` hint that
# is both unactionable (transient, read-only) and moot — the nosuid
# FUSE mount means the helper can never run, so Chromium either uses
# the user-namespace sandbox or gets --no-sandbox (#884). Report that
# once and stop; _doctor_check_effective_sandbox reports which.
#
# _DOCTOR_DEB_SANDBOX overrides the hardcoded deb path (test hook; the
# default is the real install location, so production is unaffected).
#
# Usage: _doctor_check_chrome_sandbox [electron_path] [package_type]
_doctor_check_chrome_sandbox() {
	local electron_path="${1:-}"
	local package_type="${2:-}"
	local sandbox_path
	if [[ $package_type == 'appimage' ]]; then
		_info 'Chrome sandbox: setuid helper not used' \
			'(AppImage mounts nosuid)'
		return 0
	fi
	if [[ -n $electron_path ]]; then
		# A specific binary is running: only its own chrome-sandbox is
		# relevant.
		sandbox_path="$(dirname "$electron_path")/chrome-sandbox"
	else
		# No binary path known: fall back to the deb install location.
		sandbox_path="${_DOCTOR_DEB_SANDBOX:-}"
		[[ -n $sandbox_path ]] \
			|| sandbox_path='/usr/lib/claude-desktop-unofficial/chrome-sandbox'
	fi
	if [[ -f $sandbox_path ]]; then
		local sandbox_perms sandbox_owner
		sandbox_perms=$(stat -c '%a' "$sandbox_path" 2>/dev/null) || true
		sandbox_owner=$(stat -c '%U' "$sandbox_path" 2>/dev/null) || true
		if [[ $sandbox_perms == '4755' && $sandbox_owner == 'root' ]]; then
			_pass "Chrome sandbox: permissions OK ($sandbox_path)"
		else
			_fail "Chrome sandbox: perms=${sandbox_perms:-?},\
 owner=${sandbox_owner:-?}"
			_info "Fix: sudo chown root:root $sandbox_path"
			_info "     sudo chmod 4755 $sandbox_path"
		fi
	else
		_warn "Chrome sandbox not found at $sandbox_path"
	fi
}

# Report whether the sandbox is actually *disabled at runtime*, not just
# whether the setuid helper's file permissions look correct. #804: on
# Wayland, deb/nix launches pass --no-sandbox unconditionally (unless
# CLAUDE_FORCE_SANDBOX=1), so _doctor_check_chrome_sandbox above can PASS
# on file permissions while the sandbox is disabled the moment Electron
# actually launches. #884: the AppImage passes --no-sandbox only when
# user namespaces are unavailable. This check reports on both directly, by
# building the real argv the launcher would use rather than
# re-deriving the same rule a second time (see the "single source of
# truth" note on build_electron_args -- this project has been burned by
# switch-list drift before, hence tools/chromium-switch-smoke.sh).
#
# Requires: build_electron_args to be in scope (sourced from
#           launcher-common.sh, which sources this file -- see the file
#           header), and is_wayland/use_x11_on_wayland already set by a
#           prior detect_display_backend call -- same precondition
#           build_electron_args itself documents, deliberately not
#           re-detected here so callers (and tests) stay in control of
#           the scenario the same way every build_electron_args test
#           already does. Guarded below, same as load_launcher_config
#           above: a standalone `source doctor.sh` (doctor.bats) has
#           neither in scope.
#
# Usage: _doctor_check_effective_sandbox <package_type>
_doctor_check_effective_sandbox() {
	local package_type="${1:-deb}"
	# rpm packages reuse the deb argv-building path verbatim (see
	# rpm.sh), so normalize here too -- otherwise a future call site
	# passing the literal 'rpm' would skip build_electron_args's
	# deb/nix-only --no-sandbox branch and wrongly report the sandbox
	# as enabled.
	[[ $package_type == 'rpm' ]] && package_type='deb'
	declare -F build_electron_args > /dev/null || return 0

	local electron_args
	build_electron_args "$package_type"

	local arg has_no_sandbox=false
	for arg in "${electron_args[@]}"; do
		[[ $arg == '--no-sandbox' ]] && has_no_sandbox=true
	done

	if [[ $has_no_sandbox == true && $package_type == 'appimage' ]]; then
		local reason
		reason=$(_userns_sandbox_block_reason)
		_warn 'Chrome sandbox: disabled at runtime' \
			"(AppImage: ${reason:-user namespaces unavailable})"
		_info 'The AppImage cannot use the setuid chrome-sandbox helper, and'
		_info 'Chromium needs unprivileged user namespaces to sandbox without'
		_info 'it -- see #884. On Ubuntu 24.04+, the .deb installs an AppArmor'
		_info 'profile that allows them for its own binary only.'
	elif [[ $has_no_sandbox == true ]]; then
		_warn 'Chrome sandbox: disabled at runtime (--no-sandbox on Wayland)'
		_info 'Regardless of the file-permission result above, the sandbox is'
		_info 'not actually engaged for this session -- see #804.'
		_info 'Fix: set CLAUDE_FORCE_SANDBOX=1 if your system does not need'
		_info '     this workaround (Ubuntu-family systems: it is very'
		_info '     likely safe, see the userns/AppArmor check below).'
	else
		_pass 'Chrome sandbox: enabled at runtime'
	fi
}

# Report the active display server (Wayland/X11) and, on Wayland, the
# desktop and whether Electron runs natively (CLAUDE_USE_WAYLAND=1) or
# via XWayland (the default: mature rendering/IME/HiDPI path). Since
# #690 native Wayland routes Quick Entry's global hotkey through the
# XDG GlobalShortcuts portal, so it works on GNOME and KDE (after the
# one-time permission dialog) and is lost only on wlroots compositors,
# whose portal has no GlobalShortcuts backend. Before #690 the tip
# here said native Wayland "disables global hotkeys" — inverted
# (#862). Fails when neither DISPLAY nor WAYLAND_DISPLAY is set (TTY /
# broken session).
#
# Usage: _doctor_check_display_server
_doctor_check_display_server() {
	if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
		_pass "Display server: Wayland (WAYLAND_DISPLAY=$WAYLAND_DISPLAY)"
		local desktop="${XDG_CURRENT_DESKTOP:-unknown}"
		_info "Desktop: $desktop"
		if [[ "${CLAUDE_USE_WAYLAND:-}" == '1' ]]; then
			_info 'Mode: native Wayland (CLAUDE_USE_WAYLAND=1)'
		else
			_info 'Mode: X11 via XWayland (default)'
			_info 'Tip: Set CLAUDE_USE_WAYLAND=1 for native Wayland'
			_info '     (global hotkey via the GlobalShortcuts portal on' \
				'GNOME/KDE; lost on wlroots compositors)'
		fi
	elif [[ -n "${DISPLAY:-}" ]]; then
		_pass "Display server: X11 (DISPLAY=$DISPLAY)"
	else
		_fail "No display server detected" \
			"(DISPLAY and WAYLAND_DISPLAY are unset)"
		_info 'Fix: Run from within an X11 or Wayland session, not a TTY'
	fi
}

# Run all diagnostic checks and print results
# Arguments: $1 = electron path (optional, for package-specific checks)
#            $2 = package type: deb|rpm|nix|appimage (optional, default
#                 'deb' -- matches every call site except appimage.sh;
#                 read by _doctor_check_effective_sandbox's #804 check
#                 and by _doctor_check_chrome_sandbox's appimage
#                 exemption (#785))
run_doctor() {
	local electron_path="${1:-}"
	local package_type="${2:-deb}"
	local _doctor_failures=0
	# Recorded by _doctor_check_pkg_version, consumed by
	# _check_official_drift (dynamic scope makes the helper's assignment
	# land on this local).
	local _installed_pkg_version=''
	# Flipped true by any Cowork stack check that isn't green, so the
	# section summary can report readiness without recomputing.
	local _cowork_incomplete=false

	# Doctor must see the same environment a launch would: the per-user
	# config file can carry the launcher vars this run inspects
	# (COWORK_VM_BACKEND=bwrap is the exact #772 persona). Guarded — a
	# standalone `source doctor.sh` (doctor.bats) has no
	# launcher-common.sh in scope. log_message no-ops here because the
	# doctor path never runs setup_logging.
	declare -F load_launcher_config > /dev/null && load_launcher_config
	_doctor_colors

	# Distro ID is shared between the IM-module check (#550) and the
	# Cowork Mode section further down. Resolve once.
	local _distro_id
	_distro_id=$(_cowork_distro_id)

	echo -e "${_bold}Claude Desktop Diagnostics${_reset}"
	echo '================================'
	echo

	# -- Installed package version --
	_doctor_check_pkg_version "$electron_path" "$package_type"

	# -- Version drift vs. the official pool (best-effort, network) --
	_check_official_drift

	# -- Package-name collision with Anthropic's APT repo --
	_check_name_collision

	# -- Display server --
	_doctor_check_display_server

	# -- Input method (IBus / GTK) --
	_doctor_check_im_modules "$_distro_id"

	# -- Legacy 2.x env knobs (no longer honored post-rebase) --
	_check_legacy_env

	# -- Org plugins left in the pre-18.35363.2 directory (#1002) --
	_doctor_check_legacy_org_plugins

	# -- Electron binary --
	_doctor_check_electron_binary "$electron_path"

	# -- Chrome sandbox permissions --
	_doctor_check_chrome_sandbox "$electron_path" "$package_type"

	# -- Chrome sandbox effective runtime state (#804) --
	# detect_display_backend sets is_wayland/use_x11_on_wayland, which
	# _doctor_check_effective_sandbox's build_electron_args call needs;
	# guarded the same way load_launcher_config is above -- doctor.bats
	# sources doctor.sh standalone, with neither function in scope.
	declare -F detect_display_backend > /dev/null && detect_display_backend
	_doctor_check_effective_sandbox "$package_type"

	# -- User-namespace sandbox (Ubuntu 24.04+ AppArmor) --
	_doctor_check_userns_apparmor

	# -- SingletonLock --
	local config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/Claude"
	_doctor_check_singleton_lock "$config_dir"

	# -- Password store --
	_doctor_check_password_store
	_doctor_check_keyring_persistence

	# -- Device key (#913) --
	_doctor_check_device_key "$config_dir"

	# -- Tray icon (#604) --
	_doctor_check_tray_icon

	# -- MCP config --
	local mcp_config="$config_dir/claude_desktop_config.json"
	if [[ -f $mcp_config ]]; then
		if command -v python3 &>/dev/null; then
			# -I: isolated mode. Without it python3 puts the current
			# directory first on sys.path, so a json.py wherever the
			# user ran --doctor from would run as them
			# (GHSA-gjfj-hprp-x5qm). Every python3 call here uses it.
			if python3 -I -c \
			"import json,sys; json.load(open(sys.argv[1]))" \
			"$mcp_config" 2>/dev/null; then
				_pass "MCP config: valid JSON ($mcp_config)"
				# Check if any MCP servers are configured
				local server_count
				server_count=$(python3 -I -c "
import json,sys
with open(sys.argv[1]) as f:
    cfg = json.load(f)
servers = cfg.get('mcpServers', {})
print(len(servers))
" "$mcp_config" 2>/dev/null) || server_count='0'
				_info "MCP servers configured: $server_count"
			else
				_fail "MCP config: invalid JSON"
				_info "Fix: Check $mcp_config for syntax errors"
				_info "Tip: python3 -I -m json.tool '$mcp_config'" \
					'to see the error'
			fi
		elif command -v node &>/dev/null; then
			if node -e \
			"JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" \
			"$mcp_config" 2>/dev/null; then
				_pass "MCP config: valid JSON ($mcp_config)"
			else
				_fail "MCP config: invalid JSON"
				_info "Fix: Check $mcp_config for syntax errors"
			fi
		else
			_warn "MCP config: exists but cannot validate" \
				"(no python3 or node available)"
		fi
	else
		_info "MCP config: not found at $mcp_config (OK if not using MCP)"
	fi

	# -- Node.js (needed by MCP servers) --
	if command -v node &>/dev/null; then
		local node_version
		node_version=$(node --version 2>/dev/null) || true
		local node_major="${node_version#v}"
		node_major="${node_major%%.*}"
		if ((node_major >= 20)); then
			_pass "Node.js: $node_version"
		elif ((node_major >= 1)); then
			_warn "Node.js: $node_version (v20+ recommended for MCP servers)"
			_info 'Fix: Update Node.js to v20 or later'
		fi
		_info "Path: $(command -v node)"
	else
		_warn 'Node.js: not found (required for MCP servers)'
		_info 'Fix: Install Node.js v20+ from https://nodejs.org'
	fi

	# -- Desktop integration --
	_doctor_check_desktop_entry "$electron_path"
	_doctor_check_file_manager_entries

	# -- Disk space --
	_doctor_check_disk_space "$config_dir"

	# -- Cowork Mode --
	echo
	echo -e "${_bold}Cowork Mode${_reset}"
	echo '----------------'

	# The official Linux client runs Cowork as coworkd + QEMU/KVM; the
	# bwrap backend is ours and opt-in (patch_cowork_bwrap, checked
	# below). Report the KVM stack honestly. Cowork absence is never a
	# _fail — the app works fine without it.
	_check_kvm
	_check_vhost_vsock
	# Resources dir sits next to the Electron ELF in the official
	# co-located layout (deb/rpm/AppImage/Nix all preserve it); the
	# bundled virtiofsd lives there.
	local _resources_dir=''
	[[ -n $electron_path ]] &&
		_resources_dir="$(dirname "$electron_path")/resources"
	_check_cowork_stack "$_distro_id" "$_resources_dir"

	# One-line readiness summary (the checks above flip
	# _cowork_incomplete on any non-green result).
	if [[ $_cowork_incomplete == true ]]; then
		_info 'Cowork: unavailable until the KVM stack is complete' \
			'(see above)'
	else
		_info 'Cowork isolation: KVM (official)'
	fi

	# Device registration (#780) — diagnostic only, never
	# feeds _cowork_incomplete.
	_check_device_registry "$config_dir"

	# Bwrap fallback (opt-in, patch_cowork_bwrap). Set
	# COWORK_VM_BACKEND=bwrap to route Cowork through the bundled Node
	# daemon + bubblewrap instead of the KVM microVM — for hosts that
	# can't do KVM/vhost-vsock (ChromeOS Crostini, #772). These
	# diagnostics run only when that flag is set. Any other non-empty
	# value is a 2.x knob the official client ignores.
	local _cvb="${COWORK_VM_BACKEND:-}"
	if [[ -n $_cvb ]]; then
		if [[ ${_cvb,,} == 'bwrap' ]]; then
			echo
			_info 'COWORK_VM_BACKEND=bwrap: Cowork routes through the' \
				'bubblewrap fallback daemon (opt-in).'
			_doctor_check_bwrap_node "$_resources_dir"
			_doctor_check_bwrap_fallback "$_distro_id" "$package_type"
		else
			_info "COWORK_VM_BACKEND=$_cvb: not read by the official" \
				'client (2.x knob)'
		fi
	fi

	# Short NAME_MAX on the host's ~/.claude tree (eCryptfs etc.)
	# blocks cowork session init with ENAMETOOLONG — see #590.
	_doctor_check_filename_limit

	# -- Orphaned cowork-vm-service daemon --
	_doctor_check_cowork_daemon

	# -- Recent crashes --
	# Surfaces the GPU process FATAL pattern (#583) before users
	# notice the in-app "Claude crashed repeatedly" prompt.
	_doctor_check_recent_crashes "$electron_path"

	# -- Log file --
	local log_path
	log_path="${XDG_CACHE_HOME:-$HOME/.cache}"
	log_path="$log_path/claude-desktop-debian/launcher.log"
	if [[ -f $log_path ]]; then
		local log_size
		log_size=$(stat -c '%s' "$log_path" 2>/dev/null) || log_size=0
		local log_size_kb=$((log_size / 1024))
		if ((log_size_kb > 10240)); then
			_warn "Log file: ${log_size_kb}KB" \
				"(consider clearing: rm '$log_path')"
		else
			_pass "Log file: ${log_size_kb}KB ($log_path)"
		fi
	else
		_info 'Log file: not yet created (OK)'
	fi

	# -- Summary --
	echo
	if ((_doctor_failures == 0)); then
		echo -e "${_green}${_bold}All checks passed.${_reset}"
	else
		echo -e "${_red}${_bold}${_doctor_failures} check(s) failed.${_reset}"
		echo 'See above for fixes.'
	fi

	return "$_doctor_failures"
}
