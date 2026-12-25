#!/usr/bin/env bats
#
# official-deb-resolve.bats
# resolve_official_deb (scripts/setup/official-deb.sh) feeds the nightly
# check-claude-version job, which writes what it returns into
# official-deb.sh, a tag, and a signed release. GHSA-rpx9-7387-pwmh:
# it used to take the Packages index unverified and every field
# verbatim, and its stanza match accepted any package. These tests pin
# the fixes:
#
#   - the index is accepted only through a Release file signed by the
#     pinned key (fingerprint checked), in the stable suite, in date,
#     and by the hash that Release lists
#   - only Package: claude-desktop stanzas count
#   - version, pool path, SHA-256 and size must have their exact shape
#
# Each test builds a small signed repository under file:// with a test
# key made in setup_file, so the real curl and gpgv paths run; nothing
# is stubbed but the key and the base URL.

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

setup_file() {
	export KEYS_DIR="$BATS_FILE_TMPDIR/keys"
	mkdir -p "$KEYS_DIR"
	chmod 700 "$KEYS_DIR"

	# Two signing keys: the one the tests pin, and a stranger.
	local name
	for name in good other; do
		mkdir -m 700 "$KEYS_DIR/$name"
		GNUPGHOME="$KEYS_DIR/$name" gpg --batch --quiet --passphrase '' \
			--quick-gen-key "$name <$name@example.invalid>" \
			ed25519 sign never 2>/dev/null
		GNUPGHOME="$KEYS_DIR/$name" gpg --batch --armor \
			--export > "$KEYS_DIR/$name.asc"
		GNUPGHOME="$KEYS_DIR/$name" gpg --batch --with-colons \
			--list-keys | awk -F: '
				# The fingerprint record of gpg --with-colons output.
				$1 == "fpr" { print $10; exit }  # codespell:ignore
			' > "$KEYS_DIR/$name.fingerprint"
	done
}

setup() {
	# shellcheck source=scripts/_common.sh
	source "$PROJECT_ROOT/scripts/_common.sh"
	# shellcheck source=scripts/setup/official-deb.sh
	source "$PROJECT_ROOT/scripts/setup/official-deb.sh"

	REPO="$BATS_TEST_TMPDIR/repo"
	OFFICIAL_APT_BASE="file://$REPO"
	OFFICIAL_APT_KEY_FILE="$KEYS_DIR/good.asc"
	OFFICIAL_APT_KEY_FPR=$(<"$KEYS_DIR/good.fingerprint")
	export OFFICIAL_INDEX_ATTEMPTS=2 OFFICIAL_INDEX_DELAY=0
	SHA_A=$(printf 'a%.0s' {1..64})
	VALID_UNTIL=$(date -u -d '+30 days' '+%a, %d %b %Y %H:%M:%S UTC')
	SUITE='stable'
	SIGNER='good'
}

# One Packages stanza. Usage: stanza PACKAGE VERSION [FILENAME [SHA]]
stanza() {
	local pkg="$1" ver="$2"
	local file="${3:-}"
	[[ -n $file ]] \
		|| file="pool/main/c/claude-desktop/claude-desktop_${ver}_amd64.deb"
	printf 'Package: %s\nVersion: %s\nArchitecture: amd64\n' "$pkg" "$ver"
	printf 'Filename: %s\nSize: 123456\nSHA256: %s\n\n' \
		"$file" "${4:-$SHA_A}"
}

# Publish PACKAGES (stdin) as the amd64 index: the by-hash file, a
# Release listing its hash (honouring SUITE and VALID_UNTIL), and a
# detached Release.gpg by SIGNER.
publish() {
	local dist="$REPO/dists/stable" index hash
	mkdir -p "$dist/main/binary-amd64/by-hash/SHA256"
	index="$BATS_TEST_TMPDIR/Packages"
	cat > "$index"
	hash=$(sha256sum "$index")
	hash="${hash%% *}"
	cp "$index" "$dist/main/binary-amd64/by-hash/SHA256/$hash"
	cp "$index" "$dist/main/binary-amd64/Packages"
	{
		printf 'Origin: Anthropic\nSuite: %s\nCodename: stable\n' "$SUITE"
		printf 'Valid-Until: %s\nAcquire-By-Hash: yes\nSHA256:\n' \
			"$VALID_UNTIL"
		printf ' %s %s main/binary-amd64/Packages\n' \
			"$hash" "$(stat -c %s "$index")"
	} > "$dist/Release"
	sign_release
}

sign_release() {
	rm -f "$REPO/dists/stable/Release.gpg"
	GNUPGHOME="$KEYS_DIR/$SIGNER" gpg --batch --quiet --armor \
		--detach-sign -o "$REPO/dists/stable/Release.gpg" \
		"$REPO/dists/stable/Release"
}

# Assert a refused resolve: non-zero, the message, and no value left.
assert_refused() {
	[[ $status -ne 0 ]]
	[[ $output == *"$1"* ]]
}

@test "resolve: a signed index resolves to its newest claude-desktop" {
	{
		stanza claude-desktop 19.9903.1
		stanza claude-desktop 19.39161.1
		stanza claude-desktop 19.28495.1
	} | publish

	resolve_official_deb amd64
	[[ $resolved_official_version == '19.39161.1' ]]
	[[ $resolved_official_filename == \
		'pool/main/c/claude-desktop/claude-desktop_19.39161.1_amd64.deb' ]]
	[[ $resolved_official_sha256 == "$SHA_A" ]]
	[[ $resolved_official_size == '123456' ]]
}

@test "resolve: a stanza for another package is ignored, not picked" {
	{
		stanza claude-desktop 19.1
		stanza claude-desktop-beta 999.0 pool/main/c/b/b_999.0_amd64.deb
		stanza some-other-pkg 998.0
	} | publish

	resolve_official_deb amd64
	[[ $resolved_official_version == '19.1' ]]
}

@test "resolve: a shell payload in Version is refused and never runs" {
	local marker="$BATS_TEST_TMPDIR/ran"
	stanza claude-desktop "99.0\";touch $marker;\"" \
		pool/main/c/claude-desktop/claude-desktop_99.0_amd64.deb | publish

	run resolve_official_deb amd64
	assert_refused 'Unexpected official version'
	[[ ! -e $marker ]]
}

@test "resolve: a pool path that is not the version's own .deb is refused" {
	stanza claude-desktop 19.1 pool/main/c/claude-desktop/evil.deb | publish

	run resolve_official_deb amd64
	assert_refused 'Unexpected official pool path'
}

@test "resolve: a pool path for the other arch is refused" {
	stanza claude-desktop 19.1 \
		pool/main/c/claude-desktop/claude-desktop_19.1_arm64.deb | publish

	run resolve_official_deb amd64
	assert_refused 'Unexpected official pool path'
}

@test "resolve: a SHA-256 that is not 64 lowercase hex is refused" {
	local bad
	for bad in "${SHA_A:0:63}" "${SHA_A^^}" "${SHA_A:0:63}|"; do
		rm -rf "$REPO"
		stanza claude-desktop 19.1 '' "$bad" | publish
		run resolve_official_deb amd64
		assert_refused 'Unexpected official SHA-256'
	done
}

@test "resolve: a Size that is not digits is refused" {
	stanza claude-desktop 19.1 | sed 's/^Size: 123456$/Size: 12x/' | publish

	run resolve_official_deb amd64
	assert_refused 'Unexpected official size'
}

@test "resolve: a pin character (quote, pipe, ampersand) never gets through" {
	local bad
	for bad in "19.1'" '19.1|x' '19.1&' '19.1\x'; do
		rm -rf "$REPO"
		stanza claude-desktop "$bad" \
			pool/main/c/claude-desktop/claude-desktop_19.1_amd64.deb \
			| publish
		run resolve_official_deb amd64
		assert_refused 'Unexpected official version'
	done
}

@test "resolve: a Release signed by another key is refused" {
	SIGNER='other'
	stanza claude-desktop 19.1 | publish

	run resolve_official_deb amd64
	assert_refused 'not signed by'
}

@test "resolve: a good signature by a key other than the pin is refused" {
	# The key file holds the signer, but the pin names someone else, so
	# only the VALIDSIG fingerprint check can refuse it.
	stanza claude-desktop 19.1 | publish
	OFFICIAL_APT_KEY_FPR=$(<"$KEYS_DIR/other.fingerprint")

	run resolve_official_deb amd64
	assert_refused 'not signed by'
}

@test "resolve: a Release edited after signing is refused" {
	stanza claude-desktop 19.1 | publish
	printf 'Label: tampered\n' >> "$REPO/dists/stable/Release"

	run resolve_official_deb amd64
	assert_refused 'not signed by'
}

@test "resolve: an index that does not match its signed hash is refused" {
	stanza claude-desktop 19.1 | publish
	local f
	for f in "$REPO"/dists/stable/main/binary-amd64/by-hash/SHA256/*; do
		stanza claude-desktop 99.0 >> "$f"
	done

	run resolve_official_deb amd64
	assert_refused 'does not match its signed hash'
}

@test "resolve: the plain Packages path is never read, only the by-hash one" {
	stanza claude-desktop 19.1 | publish
	stanza claude-desktop 99.0 \
		> "$REPO/dists/stable/main/binary-amd64/Packages"

	resolve_official_deb amd64
	[[ $resolved_official_version == '19.1' ]]
}

@test "resolve: an expired Release is refused" {
	VALID_UNTIL=$(date -u -d '-1 day' '+%a, %d %b %Y %H:%M:%S UTC')
	stanza claude-desktop 19.1 | publish

	run resolve_official_deb amd64
	assert_refused 'expired'
}

@test "resolve: a Release with no Valid-Until is refused" {
	VALID_UNTIL='not a date'
	stanza claude-desktop 19.1 | publish

	run resolve_official_deb amd64
	assert_refused 'no readable Valid-Until'
}

@test "resolve: a Release for another suite is refused" {
	SUITE='beta'
	stanza claude-desktop 19.1 | publish

	run resolve_official_deb amd64
	assert_refused 'not the stable suite'
}

@test "resolve: a Release that does not list this arch's index is refused" {
	stanza claude-desktop 19.1 | publish
	sed -i 's|main/binary-amd64/Packages|main/binary-arm64/Packages|' \
		"$REPO/dists/stable/Release"
	sign_release

	run resolve_official_deb amd64
	assert_refused 'lists no main/binary-amd64/Packages'
}

@test "resolve: a bad signature is retried, then refused" {
	stanza claude-desktop 19.1 | publish
	printf 'Label: tampered\n' >> "$REPO/dists/stable/Release"

	run resolve_official_deb amd64
	assert_refused 'not signed by'
	[[ $output == *'attempt 1/2 failed'* ]]
	[[ $output != *'attempt 2/2 failed'* ]]
}

@test "resolve: a Release and signature from two publishes recover on retry" {
	# The first Release fetch sees an older Release than the signature
	# covers: what a publish landing between the two requests looks like.
	stanza claude-desktop 19.1 | publish
	local dist="$REPO/dists/stable"
	cp "$dist/Release" "$BATS_TEST_TMPDIR/Release.new"
	printf 'Label: older\n' >> "$dist/Release"
	export RACE_FLAG="$BATS_TEST_TMPDIR/raced"
	export RACE_NEW="$BATS_TEST_TMPDIR/Release.new"
	export RACE_RELEASE="$dist/Release"
	curl() {
		command curl "$@" || return
		if [[ ${*: -1} == */dists/stable/Release && ! -e $RACE_FLAG ]]; then
			: > "$RACE_FLAG"
			cp "$RACE_NEW" "$RACE_RELEASE"
		fi
	}

	resolve_official_deb amd64
	[[ $resolved_official_version == '19.1' ]]
	[[ -e $RACE_FLAG ]]
}

@test "resolve: an unsupported arch is refused before any fetch" {
	run resolve_official_deb riscv64
	assert_refused 'Unsupported architecture'
}

@test "resolve: a refused call clears the values an earlier call set" {
	stanza claude-desktop 19.1 | publish
	resolve_official_deb amd64
	[[ $resolved_official_version == '19.1' ]]

	SIGNER='other'
	sign_release
	resolve_official_deb amd64 || true
	[[ -z $resolved_official_version ]]
	[[ -z $resolved_official_filename ]]
	[[ -z $resolved_official_sha256 ]]
	[[ -z $resolved_official_size ]]
}

@test "official key: the committed key file is the pinned fingerprint" {
	# Re-source to read the shipped values, not the test overrides.
	source "$PROJECT_ROOT/scripts/setup/official-deb.sh"
	local fprs
	fprs=$(GNUPGHOME="$BATS_TEST_TMPDIR" gpg --batch --with-colons \
		--show-keys "$OFFICIAL_APT_KEY_FILE" 2>/dev/null \
		| awk -F: '
			$1 == "pub" { p = 1; next }
			p && $1 == "fpr" { print $10; p = 0 }  # codespell:ignore
		')
	[[ $fprs == "$OFFICIAL_APT_KEY_FPR" ]]
	[[ $OFFICIAL_APT_KEY_FPR == '31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE' ]]
}
