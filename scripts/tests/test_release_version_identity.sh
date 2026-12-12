#!/bin/sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CHECK="$HERE/../check-release-version-identity.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir "$TMP/candidate"

printf old >"$TMP/candidate/linux-test-1-r1.apk"
(cd "$TMP/candidate" && sha256sum linux-test-1-r1.apk) >"$TMP/old-sums"
sh "$CHECK" "$TMP/candidate" "$TMP/old-sums" >/dev/null

printf changed >"$TMP/candidate/linux-test-1-r1.apk"
if sh "$CHECK" "$TMP/candidate" "$TMP/old-sums" >/dev/null 2>&1; then
	echo "same-version drift was accepted" >&2
	exit 1
fi

mv "$TMP/candidate/linux-test-1-r1.apk" "$TMP/candidate/linux-test-1-r2.apk"
sh "$CHECK" "$TMP/candidate" "$TMP/old-sums" >/dev/null

expect_failure() {
	if sh "$CHECK" "$TMP/candidate" "$1" >/dev/null 2>&1; then
		echo "accepted $2" >&2
		exit 1
	fi
}
: > "$TMP/invalid"
expect_failure "$TMP/invalid" "empty manifest"
sha256sum < "$TMP/old-sums" > "$TMP/invalid"
expect_failure "$TMP/invalid" "manifest without APKs"
cat "$TMP/old-sums" "$TMP/old-sums" > "$TMP/invalid"
expect_failure "$TMP/invalid" "duplicate entry"
echo "bad  kernel.apk" > "$TMP/invalid"
expect_failure "$TMP/invalid" "short digest"
sed 's/^./z/' "$TMP/old-sums" > "$TMP/invalid"
expect_failure "$TMP/invalid" "nonhex digest"

mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/bin/sh
echo "HTTP/2.0 $LOOKUP"
[ "$LOOKUP" = 200 ]
EOF
cat > "$TMP/bin/curl" <<'EOF'
#!/bin/sh
cat "$MANIFEST"
EOF
chmod +x "$TMP/bin/gh" "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH" MANIFEST="$TMP/missing"
LOOKUP=404 sh "$CHECK" "$TMP/candidate" --rolling >/dev/null
for status in 403 500 offline; do
	LOOKUP=$status expect_failure --rolling "lookup error $status"
done
LOOKUP=200 expect_failure --rolling "missing manifest on existing release"
LOOKUP=200 MANIFEST="$TMP/old-sums" sh "$CHECK" "$TMP/candidate" --rolling >/dev/null

echo "release version identity tests passed"
