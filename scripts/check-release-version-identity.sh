#!/bin/sh
# Refuse to replace an APK's bytes without changing its pkgver-pkgrel filename.
set -eu

[ "$#" -eq 2 ] || {
	echo "usage: $0 CANDIDATE_DIR EXISTING_SHA256SUMS_OR_URL|--rolling" >&2
	exit 2
}
candidate_dir=$1
existing_source=$2

fail() { echo "release identity check failed: $*" >&2; exit 1; }
[ -d "$candidate_dir" ] || fail "candidate directory missing: $candidate_dir"

old_sums=$(mktemp)
trap 'rm -f "$old_sums"' EXIT HUP INT TERM
# Only a missing release may bootstrap the channel. A missing asset on an
# existing release, a permissions error or an outage must block publication.
if [ "$existing_source" = --rolling ]; then
	if ! gh api --include 'repos/{owner}/{repo}/releases/tags/alpine-latest' >"$old_sums"; then
		if head -n 1 "$old_sums" | grep -qE '^HTTP/[^ ]+ 404([[:space:]]|$)'; then
			echo "no existing alpine-latest release; skipping first-build comparison"
			exit 0
		fi
		fail "cannot determine whether alpine-latest exists"
	fi
	existing_source=https://github.com/denysvitali/dc-1-pmos/releases/download/alpine-latest/SHA256SUMS
fi
case $existing_source in
	http://*|https://*|file://*)
		curl -fsSL --retry 3 "$existing_source" >"$old_sums" ||
			fail "cannot fetch existing manifest: $existing_source"
		;;
	*) [ -f "$existing_source" ] || fail "existing manifest missing: $existing_source"
		cp "$existing_source" "$old_sums" ;;
esac

# An empty, malformed or duplicate entry must not make an existing version
# look like a new filename. Accept both sha256sum text and binary markers.
awk '
	{
		name = $2
		sub(/^\*/, "", name)
		if (NF != 2 || length($1) != 64 || $1 ~ /[^0-9a-f]/ ||
		    name == "" || name ~ /\// || seen[name]++) bad = 1
		if (name ~ /\.apk$/) apks++
	}
	END { exit (bad || !apks) }
' "$old_sums" || fail "invalid existing manifest or no APK entries"

for apk in "$candidate_dir"/*.apk; do
	[ -f "$apk" ] || fail "candidate contains no APKs"
	name=${apk##*/}
	old=$(awk -v wanted="$name" '
		{ file=$2; sub(/^\*/, "", file); if (file == wanted) print $1 }
	' "$old_sums")
	[ -n "$old" ] || continue
	new=$(sha256sum "$apk" | cut -d' ' -f1)
	[ "$new" = "$old" ] || fail \
		"$name changed ($old -> $new) without a pkgver-pkgrel bump"
	echo "unchanged version kept byte identity: $name"
done

echo "cross-release APK identity passed"
