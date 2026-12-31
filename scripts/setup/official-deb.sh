# shellcheck shell=bash
#===============================================================================
# Official Claude Desktop .deb acquisition: resolve, download, verify,
# extract. Replaced the Windows-installer download path in the v3.0.0
# official-Linux rebase.
#
# The official APT repository is plain HTTPS (no bot challenge), so both
# resolution and download are curl/wget-able. Extraction deliberately
# avoids dpkg-deb so rpm-family and Arch hosts can build: ar + tar handle
# every Debian archive member.
#
# Sourced by: build.sh, tools/patch-necessity-audit.sh
# Sourced globals:
#   work_dir, architecture, local_deb_path (optional), release_tag (optional)
# Modifies globals:
#   claude_extract_dir, version, official_deb_url, official_deb_sha256,
#   official_deb_filename, official_deb_depends, official_deb_recommends,
#   resolved_official_version, resolved_official_filename,
#   resolved_official_sha256, resolved_official_size
#===============================================================================

OFFICIAL_APT_BASE='https://downloads.claude.ai/claude-desktop/apt/stable'

# Anthropic's repository signing key, which signs the official Release
# file. resolve_official_deb accepts a Packages index only through that
# signature. The key is the one the official .deb's postinst writes to
# /usr/share/keyrings/claude-desktop-archive-keyring.asc; a signature
# must also name this primary-key fingerprint, so swapping the key file
# alone is not enough.
OFFICIAL_APT_KEY_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OFFICIAL_APT_KEY_FILE+='/anthropic-apt-key.asc'
OFFICIAL_APT_KEY_FPR='31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE'

# Pinned artifact per architecture, seeded from the Packages indexes on
# 2026-07-04. Bumped by check-claude-version after the rebase lands.
OFFICIAL_DEB_VERSION='20.10192.1'
OFFICIAL_DEB_POOL_AMD64='pool/main/c/claude-desktop/claude-desktop_20.10192.1_amd64.deb'
OFFICIAL_DEB_SHA256_AMD64='0c9cffaaa1a3d0f8e52b950351eeb9338f110a67ebf2a2dfedb017aed05a2b61'
OFFICIAL_DEB_POOL_ARM64='pool/main/c/claude-desktop/claude-desktop_20.10192.1_arm64.deb'
OFFICIAL_DEB_SHA256_ARM64='742553fe4c8b27408a54ab02e5e0366e8a3e135188966396da9e48cf98f4273e'

# Set official_deb_url/sha256/filename from the pinned block for the
# current (or given) architecture.
official_deb_pin() {
	local arch="${1:-$architecture}"
	local pool_path

	case "$arch" in
		amd64)
			pool_path="$OFFICIAL_DEB_POOL_AMD64"
			official_deb_sha256="$OFFICIAL_DEB_SHA256_AMD64"
			;;
		arm64)
			pool_path="$OFFICIAL_DEB_POOL_ARM64"
			official_deb_sha256="$OFFICIAL_DEB_SHA256_ARM64"
			;;
		*)
			echo "Unsupported architecture for official .deb: $arch" >&2
			return 1
			;;
	esac

	official_deb_url="$OFFICIAL_APT_BASE/$pool_path"
	official_deb_filename="${pool_path##*/}"
}

# Is a pool file actually fetchable, not merely listed? The official
# Packages index can run ahead of the CDN serving the pool: the
# 2.2553.0 arm64 entry was indexed (so the cross-arch gate passed and
# the tag was cut) while the .deb itself still answered 404, and the
# tag build died on it (#859). A HEAD probe, no body. Used by
# check-claude-version before it tags; never by the pinned build.
# Usage: official_deb_pool_ready POOL_PATH
official_deb_pool_ready() {
	local pool_path="$1"

	[[ -n $pool_path ]] || return 1
	curl -fsSI --max-time 30 -o /dev/null "$OFFICIAL_APT_BASE/$pool_path"
}

# Download URL to DEST, retrying on failure with a doubling delay. One
# attempt is the wrong shape against the pool lag above: the file
# usually turns up minutes after its index entry. Attempts and the
# first delay are env-tunable so tests don't sleep. A failed attempt's
# partial file is removed so the caller never sees a truncated .deb.
# Usage: _download_official_deb URL DEST
_download_official_deb() {
	local url="$1" dest="$2"
	local attempts="${OFFICIAL_DEB_DL_ATTEMPTS:-5}"
	local delay="${OFFICIAL_DEB_DL_DELAY:-15}"
	local try

	for (( try = 1; try <= attempts; try++ )); do
		if wget -q --show-progress -O "$dest" "$url"; then
			return 0
		fi
		rm -f "$dest"
		if (( try < attempts )); then
			echo "Download attempt $try/$attempts failed;" \
				"retrying in ${delay}s..." >&2
			sleep "$delay"
			delay=$(( delay * 2 ))
		fi
	done

	echo "Failed to download $url after $attempts attempts" >&2
	return 1
}

# Did Anthropic's key sign RELEASE? SIG is the detached Release.gpg.
# gpgv must report a good signature, and its VALIDSIG line must name
# the pinned primary fingerprint. A scratch GNUPGHOME keeps this off the
# caller's keyrings. Not InRelease: gpgv 2.4 rejects the official
# InRelease as a BAD signature (apt accepts it because apt splits the
# clearsigned file itself), while the detached pair verifies.
# Usage: _verify_official_release RELEASE SIG
_verify_official_release() {
	local release="$1" sig="$2"
	local home status rc

	home=$(mktemp -d) || return 1
	if ! GNUPGHOME="$home" gpg --batch --dearmor \
		< "$OFFICIAL_APT_KEY_FILE" > "$home/key.gpg" 2>/dev/null; then
		echo "Could not read the official key $OFFICIAL_APT_KEY_FILE" >&2
		rm -rf "$home"
		return 1
	fi
	status=$(gpgv --homedir "$home" --status-fd 1 \
		--keyring "$home/key.gpg" "$sig" "$release" 2>/dev/null)
	rc=$?
	rm -rf "$home"

	# VALIDSIG <sig-key-fpr> ... <primary-key-fpr> (last field).
	if (( rc != 0 )) || ! grep -qE \
		"^\[GNUPG:\] VALIDSIG [0-9A-F]{40} .* ${OFFICIAL_APT_KEY_FPR}\$" \
		<<< "$status"; then
		echo 'The official Release file is not signed by' \
			"$OFFICIAL_APT_KEY_FPR" >&2
		return 1
	fi
}

# Is a verified Release file the stable suite, and still in date? A
# signed but expired Release could replay an older index (and walk the
# pin back to an old build); another suite would pin its builds instead.
# Usage: _check_official_release RELEASE
_check_official_release() {
	local release="$1"
	local valid_until until_epoch

	if ! grep -qx 'Suite: stable' "$release"; then
		echo 'The official Release file is not the stable suite' >&2
		return 1
	fi
	valid_until=$(grep -oP '^Valid-Until: \K.+' "$release")
	if [[ -z $valid_until ]] \
		|| ! until_epoch=$(date -d "$valid_until" +%s 2>/dev/null); then
		echo 'The official Release file has no readable Valid-Until' >&2
		return 1
	fi
	if (( until_epoch <= $(date +%s) )); then
		echo "The official Release file expired at $valid_until" >&2
		return 1
	fi
}

# The SHA-256 a Release file lists for one index path, from its SHA256:
# section. Usage: _official_release_sha256 RELEASE PATH
_official_release_sha256() {
	awk -v want="$2" '
		/^[^ ]/ { in_sha = ($0 == "SHA256:"); next }
		in_sha && $3 == want { print $1; exit }' "$1"
}

# Fetch the Packages index for ARCH into DIR/Packages through the signed
# chain: Release + Release.gpg, verified against the pinned key, then the
# index by the hash the Release lists (Acquire-By-Hash), so the index
# can't change between the two fetches. Release and Release.gpg are two
# requests, so a publish landing between them fails the signature; the
# whole fetch is retried for that.
# Usage: _fetch_verified_official_index ARCH DIR
_fetch_verified_official_index() {
	local arch="$1" dir="$2"
	local dist="$OFFICIAL_APT_BASE/dists/stable"
	local index_path="main/binary-${arch}/Packages"
	local attempts="${OFFICIAL_INDEX_ATTEMPTS:-3}"
	local delay="${OFFICIAL_INDEX_DELAY:-20}"
	local try want got

	for (( try = 1; try <= attempts; try++ )); do
		if curl -fsS --max-time 30 -o "$dir/Release" "$dist/Release" \
			&& curl -fsS --max-time 30 -o "$dir/Release.gpg" \
				"$dist/Release.gpg" \
			&& _verify_official_release "$dir/Release" "$dir/Release.gpg"
		then
			_check_official_release "$dir/Release" || return 1
			want=$(_official_release_sha256 "$dir/Release" "$index_path")
			if [[ ! $want =~ ^[0-9a-f]{64}$ ]]; then
				echo "The official Release file lists no $index_path" >&2
				return 1
			fi
			if curl -fsS --max-time 30 -o "$dir/Packages" \
				"$dist/main/binary-${arch}/by-hash/SHA256/$want"; then
				got=$(sha256sum "$dir/Packages")
				got="${got%% *}"
				if [[ $got == "$want" ]]; then
					return 0
				fi
				echo "The official $index_path does not match its" \
					'signed hash' >&2
				return 1
			fi
		fi
		if (( try < attempts )); then
			echo "Official index attempt $try/$attempts failed;" \
				"retrying in ${delay}s..." >&2
			sleep "$delay"
		fi
	done
	return 1
}

# Query the official Packages index for the newest claude-desktop entry.
# Used by CI (check-claude-version, official-pool-recorder), never by
# the pinned build itself. Sets resolved_official_{version,filename,
# sha256,size}.
#
# The index arrives through Anthropic's signed Release (above), and
# every field is checked before it is returned: the workflows write
# these values into official-deb.sh, a tag, and a release, so a value
# that is not a plain version, the expected pool path, or a hex digest
# fails here rather than reaching any of them (GHSA-rpx9-7387-pwmh).
#
# sort -V is sufficient for the upstream scheme (dotted numerics, no
# epochs or tildes observed); revisit if upstream ever ships either.
resolve_official_deb() {
	local arch="${1:-$architecture}"
	local dir newest version filename sha256 size want_path

	# A failed call must not leave an earlier call's values behind.
	resolved_official_version='' resolved_official_filename=''
	resolved_official_sha256='' resolved_official_size=''

	case "$arch" in
		amd64|arm64) ;;
		*)
			echo "Unsupported architecture for official .deb: $arch" >&2
			return 1
			;;
	esac

	dir=$(mktemp -d) || return 1
	if ! _fetch_verified_official_index "$arch" "$dir"; then
		echo "Could not fetch a verified official $arch index" >&2
		rm -rf "$dir"
		return 1
	fi

	# Only stanzas whose Package field is exactly claude-desktop.
	newest=$(awk -v RS='' '
		{
			p = v = f = s = z = ""
			n = split($0, lines, "\n")
			for (i = 1; i <= n; i++) {
				if (lines[i] ~ /^Package: /) p = substr(lines[i], 10)
				else if (lines[i] ~ /^Version: /) v = substr(lines[i], 10)
				else if (lines[i] ~ /^Filename: /) f = substr(lines[i], 11)
				else if (lines[i] ~ /^SHA256: /) s = substr(lines[i], 9)
				else if (lines[i] ~ /^Size: /) z = substr(lines[i], 7)
			}
			if (p == "claude-desktop" && v != "" && f != "" && s != "")
				printf "%s\t%s\t%s\t%s\n", v, f, s, z
		}' "$dir/Packages" | sort -V -k1,1 | tail -1)
	rm -rf "$dir"

	if [[ -z $newest ]]; then
		echo "No claude-desktop entry in the official $arch index" >&2
		return 1
	fi

	IFS=$'\t' read -r version filename sha256 size <<< "$newest"
	if [[ ! $version =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
		echo "Unexpected official version: ${version@Q}" >&2
		return 1
	fi
	want_path='pool/main/c/claude-desktop/'
	want_path+="claude-desktop_${version}_${arch}.deb"
	if [[ $filename != "$want_path" ]]; then
		echo "Unexpected official pool path: ${filename@Q}" >&2
		return 1
	fi
	if [[ ! $sha256 =~ ^[0-9a-f]{64}$ ]]; then
		echo "Unexpected official SHA-256: ${sha256@Q}" >&2
		return 1
	fi
	if [[ ! $size =~ ^[0-9]+$ ]]; then
		echo "Unexpected official size: ${size@Q}" >&2
		return 1
	fi

	# sha256 is read by check-claude-version.yml; size is part of the
	# documented output above.
	# shellcheck disable=SC2034
	{
		resolved_official_version="$version"
		resolved_official_filename="$filename"
		resolved_official_sha256="$sha256"
		resolved_official_size="$size"
	}

	echo "Newest official $arch package: $resolved_official_version" \
		"($resolved_official_filename)"
}

# Extract one member family (data.tar.* or control.tar.*) of a Debian
# archive into a directory, without dpkg. Handles zst/xz/gz/uncompressed.
_extract_deb_member() {
	local deb_path="$1"
	local member_prefix="$2"
	local dest_dir="$3"
	local member tar_flag

	member=$(ar t "$deb_path" | grep "^${member_prefix}\.tar" | head -1)
	if [[ -z $member ]]; then
		echo "No ${member_prefix}.tar member in $deb_path" >&2
		return 1
	fi

	case "$member" in
		*.tar.zst)	tar_flag='--zstd' ;;
		*.tar.xz)	tar_flag='-J' ;;
		*.tar.gz)	tar_flag='-z' ;;
		*.tar)		tar_flag='' ;;
		*)
			echo "Unsupported compression on $member" >&2
			return 1
			;;
	esac

	mkdir -p "$dest_dir" || return 1
	# tar_flag is intentionally unquoted: empty for plain .tar, one
	# decompression flag otherwise.
	# shellcheck disable=SC2086
	ar p "$deb_path" "$member" | tar $tar_flag -x -C "$dest_dir"
}

# Read a single field from an extracted Debian control file. Multi-line
# fields (continuation lines) are not needed for the fields we read.
_control_field() {
	local control_path="$1"
	local field="$2"

	LC_ALL=C grep -oP "^${field}: \K.*" "$control_path"
}

# Download (or copy) the pinned official .deb, verify it, and extract it
# into work_dir/claude-extract. The app tree lands at
# claude-extract/usr/lib/claude-desktop; package metadata at
# claude-extract/DEBIAN-meta/control.
fetch_official_deb() {
	section_header 'Download the official Claude Desktop .deb'

	official_deb_pin "$architecture" || exit 1
	local claude_deb_path="${work_dir:?}/$official_deb_filename"

	if [[ -n ${local_deb_path:-} ]]; then
		echo "Using local official .deb: $local_deb_path"
		if [[ ! -f $local_deb_path ]]; then
			echo "Local .deb file not found: $local_deb_path" >&2
			exit 1
		fi
		cp "$local_deb_path" "$claude_deb_path" || exit 1
		echo 'Local .deb copied to build directory'
	else
		echo "Downloading official Claude Desktop $OFFICIAL_DEB_VERSION" \
			"for $architecture..."
		_download_official_deb "$official_deb_url" "$claude_deb_path" \
			|| exit 1
		echo "Download complete: $official_deb_filename"

		if ! verify_sha256 "$claude_deb_path" "$official_deb_sha256" \
			'official Claude Desktop .deb'; then
			exit 1
		fi
	fi

	echo 'Extracting the official .deb...'
	claude_extract_dir="$work_dir/claude-extract"
	mkdir -p "$claude_extract_dir" || exit 1

	_extract_deb_member "$claude_deb_path" data "$claude_extract_dir" || {
		echo 'Failed to extract data archive from .deb' >&2
		exit 1
	}
	_extract_deb_member "$claude_deb_path" control \
		"$claude_extract_dir/DEBIAN-meta" || {
		echo 'Failed to extract control archive from .deb' >&2
		exit 1
	}

	local control_path="$claude_extract_dir/DEBIAN-meta/control"
	version=$(_control_field "$control_path" Version)
	if [[ -z $version ]]; then
		echo "Could not read Version from $control_path" >&2
		exit 1
	fi
	echo "Detected Claude version: $version"

	if [[ -z ${local_deb_path:-} && $version != "$OFFICIAL_DEB_VERSION" ]]; then
		echo "Warning: control Version ($version) differs from pinned" \
			"OFFICIAL_DEB_VERSION ($OFFICIAL_DEB_VERSION)" >&2
	fi

	# The dependency contract differs per arch (e.g. qemu-system-x86 vs
	# qemu-system-arm); packaging re-emits it verbatim rather than
	# hardcoding a copy.
	# shellcheck disable=SC2034  # build.sh exports it for packaging
	official_deb_depends=$(_control_field "$control_path" Depends)
	# shellcheck disable=SC2034  # build.sh exports it for packaging
	official_deb_recommends=$(_control_field "$control_path" Recommends)

	if [[ ! -d "$claude_extract_dir/usr/lib/claude-desktop" ]]; then
		echo 'Extracted tree missing usr/lib/claude-desktop —' \
			'upstream layout changed?' >&2
		exit 1
	fi

	# Extract wrapper version from release tag if provided
	# (e.g., v3.0.0+claude1.17377.2 -> 3.0.0; v3.0.0-rc1+claude1.17377.2
	# -> 3.0.0-rc1). Deb versions may contain hyphens; rpm.sh sanitizes
	# the RC suffix (hyphens -> dots) for the RPM Release field.
	if [[ -n ${release_tag:-} ]]; then
		local wrapper_version
		wrapper_version=$(echo "$release_tag" | \
			LC_ALL=C grep -oP \
				'^v\K[0-9]+\.[0-9]+\.[0-9]+(?:-rc[0-9]+)?(?=\+claude)')
		if [[ -n $wrapper_version ]]; then
			version="${version}-${wrapper_version}"
			echo "Package version with wrapper suffix: $version"
		else
			echo 'Warning: Could not extract wrapper version from' \
				"release tag: $release_tag" >&2
		fi
	fi

	section_footer 'Download the official Claude Desktop .deb'
}
