#!/usr/bin/env bash

# Arguments passed from the main script
version="$1"
architecture="$2"
work_dir="$3"           # The top-level build directory (e.g., ./build)
app_staging_dir="$4"    # Directory containing the prepared app files
package_name="$5"
# $6 is maintainer (unused in RPM spec, kept for parameter compatibility with deb)
description="$7"

echo '--- Starting RPM Package Build ---'
echo "Version: $version"

# RPM Version field cannot contain hyphens. If version contains a hyphen,
# split into version (before hyphen) and release (after hyphen).
# e.g., "1.1.799-1.3.3" -> rpm_version="1.1.799", rpm_release="1.3.3"
if [[ $version == *-* ]]; then
	rpm_version="${version%%-*}"
	rpm_release="${version#*-}"
	# RPM Release field cannot contain hyphens either. The wrapper
	# suffix appended in official-deb.sh can itself carry an RC suffix
	# (e.g. "3.0.0-rc1"), which lands entirely in rpm_release here since
	# the split above only cuts on the first hyphen.
	rpm_release="${rpm_release//-/.}"
	echo "RPM Version: $rpm_version"
	echo "RPM Release: $rpm_release"
else
	rpm_version="$version"
	rpm_release="1"
fi
echo "Architecture: $architecture"
echo "Work Directory: $work_dir"
echo "App Staging Directory: $app_staging_dir"
echo "Package Name: $package_name"

# Map architecture to RPM naming
case "$architecture" in
	amd64) rpm_arch='x86_64' ;;
	arm64) rpm_arch='aarch64' ;;
	*)
		echo "Unsupported architecture for RPM: $architecture" >&2
		exit 1
		;;
esac

# RPM build directories
rpmbuild_dir="$work_dir/rpmbuild"

# Clean previous RPM build structure if it exists
rm -rf "$rpmbuild_dir"

# Create RPM build directory structure
echo "Creating RPM build structure in $rpmbuild_dir..."
mkdir -p "$rpmbuild_dir"/{BUILD,RPMS,SOURCES,SPECS,SRPMS} || exit 1

# Get script directory for accessing launcher-common.sh
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Create staging area for files to include
staging_dir="$work_dir/rpm-staging"
rm -rf "$staging_dir"
mkdir -p "$staging_dir" || exit 1

# --- Create Desktop Entry ---
echo 'Creating desktop entry...'
cat > "$staging_dir/$package_name.desktop" << EOF
[Desktop Entry]
Name=Claude
Exec=/usr/bin/$package_name %u
Icon=$package_name
Type=Application
Terminal=false
Categories=Office;Utility;
MimeType=x-scheme-handler/claude;
StartupWMClass=$WM_CLASS
EOF

# --- Stage AppStream metainfo (installed via %files block below) ---
metainfo_name='io.github.aaddrick.claude-desktop-unofficial.metainfo.xml'
cp "$script_dir/$metainfo_name" "$staging_dir/$metainfo_name" || exit 1

# --- Create Launcher Script ---
echo 'Creating launcher script...'
cat > "$staging_dir/$package_name" << EOF
#!/usr/bin/env bash

# Source shared launcher library
source "/usr/lib/$package_name/launcher-common.sh"

# The official Electron binary; it auto-loads the co-located
# resources/app.asar, so no app path is ever passed (issue #696).
app_exec="/usr/lib/$package_name/claude-desktop"

# Handle --doctor flag before anything else
if [[ "\${1:-}" == '--doctor' ]]; then
	# 'rpm' is normalized to 'deb' inside the doctor's effective-sandbox
	# check, so either literal reports accurately here; kept as 'deb'
	# to match the build_electron_args call below.
	run_doctor "\$app_exec" 'deb'
	exit \$?
fi

# --version never reaches the terminal via Electron: the launcher
# redirects all app output to the log (#772). Answer it here instead.
if [[ "\${1:-}" == '--version' ]]; then
	echo "$package_name $version"
	exit 0
fi

# Setup logging and environment
setup_logging || exit 1
setup_electron_env

cleanup_replaced_desktop_ui
cleanup_orphaned_cowork_daemon
cleanup_stale_desktop_helpers
cleanup_stale_lock
cleanup_stale_vm_bundle_images
heal_autostart_entry "/usr/bin/$package_name"
heal_file_manager_entries "/usr/bin/$package_name" \
	"/usr/share/icons/hicolor/256x256/apps/$package_name.png"
backup_user_config

# Log startup info
log_message '--- Claude Desktop Launcher Start ---'
log_message "Timestamp: \$(date)"
log_message "Arguments: \$@"
log_session_env

# Check for display
if ! check_display; then
	log_message 'No display detected (TTY session)'
	echo 'Error: Claude Desktop requires a graphical desktop environment.' >&2
	echo 'Please run from within an X11 or Wayland session, not from a TTY.' >&2
	exit 1
fi

# Detect display backend
detect_display_backend
if [[ \$is_wayland == true ]]; then
	log_message 'Wayland detected'
fi
ensure_portal_app_id_entry "/usr/bin/$package_name" "$package_name"

if [[ ! -x \$app_exec ]]; then
	log_message "Error: Claude Desktop binary not found at \$app_exec"
	echo "Error: Claude Desktop binary not found at \$app_exec" >&2
	exit 1
fi

# Build Chromium switches - use 'deb' type (same sandbox behavior)
build_electron_args 'deb'

# Change to application directory
app_dir="/usr/lib/$package_name"
log_message "Changing directory to \$app_dir"
cd "\$app_dir" || { log_message "Failed to cd to \$app_dir"; exit 1; }

# Execute the official binary and keep the launcher alive so explicit
# quit can clean up Desktop-owned helpers that outlive the main process.
log_message "Executing: \$app_exec \${electron_args[*]} \$*"
run_electron_and_cleanup "\$app_exec" "\${electron_args[@]}" "\$@"
exit \$?
EOF
chmod +x "$staging_dir/$package_name"

# --- Create RPM Spec File ---
echo 'Creating RPM spec file...'

# Build icon installation commands from the official hicolor tree. The
# source basename stays upstream's claude-desktop.png; the destination
# is renamed to $package_name.png so our files never collide with the
# icons installed by Anthropic's official claude-desktop package.
icon_install_cmds=""
official_hicolor="${CLAUDE_EXTRACT_DIR:?}/usr/share/icons/hicolor"

for icon_source_path in "$official_hicolor"/*/apps/claude-desktop.png; do
	[[ -f $icon_source_path ]] || continue
	size_dir=$(basename "$(dirname "$(dirname "$icon_source_path")")")
	icon_install_cmds+="install -Dm 644 $icon_source_path %{buildroot}/usr/share/icons/hicolor/${size_dir}/apps/${package_name}.png
"
done

# CW-1: the official Cowork client probes a hardcoded, Debian-layout
# firmware list (x64: /usr/share/OVMF/OVMF_CODE{_4M,}.fd, arm64:
# /usr/share/AAVMF/AAVMF_CODE.fd) with no env override, and derives the
# VARS template by swapping CODE for VARS in the path it found. Fedora
# ships its own compat layer, but EL 9/10, openSUSE and Arch-derived
# layouts put edk2 firmware elsewhere, so Cowork breaks out of the box
# there. The %post scriptlet below links a matching CODE/VARS pair at
# the probed names when no probed path exists but a known edk2/qemu
# layout does; %postun removes the links on erase (never a real file,
# never another package's symlink). Filed upstream as the
# OVMF-probe-rigidity report.
#
# The x64 links use the un-suffixed names, so the derived VARS path is
# OVMF_VARS.fd, which EL already ships beside the missing CODE file.
# Through 3.3.9 the x64 link was OVMF_CODE_4M.fd, whose derived
# OVMF_VARS_4M.fd exists nowhere on EL (#884); %post drops that legacy
# link when it is ours so the pair is rebuilt on upgrade.
#
# fw_pairs: space-separated "code:vars" candidates, first match wins.
# Not "|": the list lands unquoted in a for loop, where | is a pipe.
if [[ $rpm_arch == 'aarch64' ]]; then
	fw_probe_dir='/usr/share/AAVMF'
	fw_probe_list='/usr/share/AAVMF/AAVMF_CODE.fd'
	fw_code_link='AAVMF_CODE.fd'
	fw_vars_link='AAVMF_VARS.fd'
	fw_legacy_link=''
	fw_pairs='/usr/share/edk2/aarch64/QEMU_EFI-pflash.raw:'
	fw_pairs+='/usr/share/edk2/aarch64/vars-template-pflash.raw'
	fw_pairs+=' /usr/share/qemu/aavmf-aarch64-code.bin:'
	fw_pairs+='/usr/share/qemu/aavmf-aarch64-vars.bin'
else
	fw_probe_dir='/usr/share/OVMF'
	fw_probe_list='/usr/share/OVMF/OVMF_CODE_4M.fd'
	fw_probe_list+=' /usr/share/OVMF/OVMF_CODE.fd'
	fw_code_link='OVMF_CODE.fd'
	fw_vars_link='OVMF_VARS.fd'
	fw_legacy_link='OVMF_CODE_4M.fd'
	fw_pairs='/usr/share/edk2/ovmf/OVMF_CODE.fd:'
	fw_pairs+='/usr/share/edk2/ovmf/OVMF_VARS.fd'
	fw_pairs+=' /usr/share/edk2/x64/OVMF_CODE.4m.fd:'
	fw_pairs+='/usr/share/edk2/x64/OVMF_VARS.4m.fd'
	fw_pairs+=' /usr/share/qemu/ovmf-x86_64-4m-code.bin:'
	fw_pairs+='/usr/share/qemu/ovmf-x86_64-4m-vars.bin'
	fw_pairs+=' /usr/share/qemu/ovmf-x86_64-code.bin:'
	fw_pairs+='/usr/share/qemu/ovmf-x86_64-vars.bin'
fi

cat > "$rpmbuild_dir/SPECS/$package_name.spec" << SPECEOF
Name:           $package_name
Version:        $rpm_version
Release:        $rpm_release%{?dist}
Summary:        $description

License:        Proprietary
URL:            https://claude.ai

# The 'claude-desktop' name is our legacy repack (<= 1.15200.x); no
# official rpm exists. Obsoletes gives dnf the automatic rename
# upgrade path; the bound mirrors the deb Conflicts/Replaces scope.
Obsoletes:      claude-desktop < 1.16000
Provides:       claude-desktop = %{version}-%{release}

# Disable automatic dependency scanning (we bundle everything)
AutoReqProv:    no

# The launcher's config backup rotation compares files with cmp. With
# AutoReqProv off nothing pulls diffutils in, and stock Fedora
# containers lack it (#997).
Requires:       diffutils

# Disable debug package generation
%define debug_package %{nil}

# Disable binary stripping (Electron binaries don't like it)
%define __strip /bin/true

# Disable build ID generation (avoids issues with Electron binaries)
%define _build_id_links none

%description
Claude is an AI assistant from Anthropic.
This package provides the desktop interface for Claude.

Supported on RPM-based Linux distributions (Fedora, RHEL, CentOS, etc.)

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}/usr/lib/$package_name
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/bin

# Install icons
$icon_install_cmds

# Copy application files (the extracted official usr/lib/claude-desktop
# tree: Electron ELF, chrome-sandbox, resources/, locales/, ...)
cp -a $app_staging_dir/. %{buildroot}/usr/lib/$package_name/

# Copy shared launcher library (launcher-common.sh sources doctor.sh
# at runtime, so both must live in the same directory)
cp $(dirname "$script_dir")/launcher-common.sh %{buildroot}/usr/lib/$package_name/
sed -i "s/@@WM_CLASS@@/$WM_CLASS/" "%{buildroot}/usr/lib/$package_name/launcher-common.sh"
cp $(dirname "$script_dir")/doctor.sh %{buildroot}/usr/lib/$package_name/

# Install desktop entry
install -Dm 644 $staging_dir/$package_name.desktop %{buildroot}/usr/share/applications/$package_name.desktop

# Install AppStream metainfo (GNOME Software / KDE Discover)
install -Dm 644 $staging_dir/$metainfo_name %{buildroot}/usr/share/metainfo/$metainfo_name

# Install launcher script
install -Dm 755 $staging_dir/$package_name %{buildroot}/usr/bin/$package_name

# Normalize file modes — the cp -r above honors the build umask, and
# the "-" first field of %defattr ships buildroot *file* modes verbatim
# (only directory modes are forced to 0755), so a umask-077 build would
# package an unreadable app.asar and a non-executable electron binary.
# Must run before the chrome-sandbox chmod below so 4755 survives.
find %{buildroot}/usr/lib/$package_name -type f -exec chmod u=rwX,go=rX {} +

# Set the chrome-sandbox suid bit in the buildroot so the /usr/lib
# directory walk in %files records 4755 in the payload (preserves #539
# without the "File listed twice" warning #609 — see %files block).
# The official data.tar records the bit, but our non-root ar|tar
# extraction strips it.
chmod 4755 %{buildroot}/usr/lib/$package_name/chrome-sandbox

%post
# Update desktop database for MIME types
update-desktop-database /usr/share/applications > /dev/null 2>&1 || true

# Cowork firmware compat symlinks (CW-1): the official client probes a
# hardcoded Debian-layout firmware list with no env override and
# derives the VARS path from the CODE path it finds. If no probed path
# exists but a known edk2/qemu layout does, link a matching pair.
#
# Drop the pre-#884 OVMF_CODE_4M.fd link first when it is ours (a
# symlink no package owns, pointing into a layout we bridge): its
# derived VARS path is missing on EL, and leaving it would also stop
# the probe below from rebuilding a working pair.
fw_legacy="$fw_probe_dir/$fw_legacy_link"
if [ -n "$fw_legacy_link" ] && [ -L "\$fw_legacy" ] \\
    && ! rpm -qf "\$fw_legacy" >/dev/null 2>&1; then
    case "\$(readlink "\$fw_legacy")" in
        /usr/share/edk2/*|/usr/share/qemu/*) rm -f "\$fw_legacy" ;;
    esac
fi
fw_have=''
for fw_probe in $fw_probe_list; do
    if [ -e "\$fw_probe" ]; then
        fw_have=1
        break
    fi
done
if [ -z "\$fw_have" ]; then
    for fw_pair in $fw_pairs; do
        fw_code="\${fw_pair%%:*}"
        fw_vars="\${fw_pair#*:}"
        [ -e "\$fw_code" ] && [ -e "\$fw_vars" ] || continue
        mkdir -p $fw_probe_dir 2>/dev/null || break
        ln -sf "\$fw_code" $fw_probe_dir/$fw_code_link 2>/dev/null || break
        echo "Cowork firmware compat symlink: $fw_probe_dir/$fw_code_link -> \$fw_code"
        # Keep a VARS file the distro already ships at the derived path.
        if [ ! -e $fw_probe_dir/$fw_vars_link ] \\
            && ln -sf "\$fw_vars" $fw_probe_dir/$fw_vars_link 2>/dev/null
        then
            echo "Cowork firmware compat symlink: $fw_probe_dir/$fw_vars_link -> \$fw_vars"
        fi
        break
    done
fi

%postun
# Update desktop database after removal
update-desktop-database /usr/share/applications > /dev/null 2>&1 || true

# CW-1 cleanup on erase only (\$1 = 0; upgrades keep the links).
# Remove a link only when it is ours: a symlink no rpm package owns
# (distro compat links, e.g. Fedora's /usr/share/OVMF entries, are
# package-owned and must survive) pointing at a layout %post bridges.
# The legacy OVMF_CODE_4M.fd name covers pre-#884 installs.
if [ "\$1" -eq 0 ]; then
    for fw_link in $fw_code_link $fw_vars_link $fw_legacy_link; do
        fw_link="$fw_probe_dir/\$fw_link"
        [ -L "\$fw_link" ] || continue
        rpm -qf "\$fw_link" >/dev/null 2>&1 && continue
        case "\$(readlink "\$fw_link")" in
            /usr/share/edk2/*|/usr/share/qemu/*) rm -f "\$fw_link" ;;
        esac
    done
    rmdir $fw_probe_dir 2>/dev/null || true
fi

%files
%defattr(-, root, root, 0755)
%attr(755, root, root) /usr/bin/$package_name
/usr/lib/$package_name
/usr/share/applications/$package_name.desktop
/usr/share/metainfo/$metainfo_name
/usr/share/icons/hicolor/*/apps/${package_name}.png
SPECEOF

echo 'RPM spec file created'

# --- Build RPM Package ---
echo 'Building RPM package...'

rpmbuild_log="$work_dir/rpmbuild.log"
rpmbuild --define "_topdir $rpmbuild_dir" \
	--define "_rpmdir $work_dir" \
	--target "$rpm_arch" \
	-bb "$rpmbuild_dir/SPECS/$package_name.spec" 2>&1 |
	tee "$rpmbuild_log"
if (( PIPESTATUS[0] != 0 )); then
	echo 'Failed to build RPM package' >&2
	exit 1
fi

# Guard against re-introducing #609. The "File listed twice" warning
# means %files has overlapping listings, and on modern rpmbuild any
# %exclude workaround silently strips the file from the payload.
if grep -qF 'File listed twice' "$rpmbuild_log"; then
	echo 'rpmbuild emitted "File listed twice" — %files has overlapping listings (see #609)' >&2
	grep -F 'File listed twice' "$rpmbuild_log" >&2
	exit 1
fi

# Find and move the built RPM (it will be in a subdirectory)
rpm_file=$(find "$work_dir" -name "${package_name}-${rpm_version}*.rpm" -type f | head -n 1)
if [[ -z $rpm_file ]]; then
	echo 'Could not find built RPM file' >&2
	exit 1
fi

# Rename to consistent format at work_dir root
# Use original $version to maintain filename compatibility with DEB and AppImage
final_rpm="$work_dir/${package_name}-${version}-1.${rpm_arch}.rpm"
if [[ $rpm_file != "$final_rpm" ]]; then
	mv "$rpm_file" "$final_rpm" || exit 1
fi

echo "RPM package built successfully: $final_rpm"
echo '--- RPM Package Build Finished ---'

exit 0
