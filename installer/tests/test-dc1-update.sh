#!/bin/sh
# Offline tests for the updater's opt-out gate, --cron deferrals and
# truthful result state.
# Mocks keep the full script away from apk, the network, and /var/lib/dc1.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
UPDATE="$HERE/../../aports/dc1-base/dc1-update"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "dc1-update test failed: $*" >&2; exit 1; }

mkdir -p "$TMP/bin" "$TMP/var"

# By default only the upgrade fails. Record calls to check the early exits.
cat >"$TMP/bin/apk" <<'EOF'
#!/bin/sh
echo "$*" >>"$DC1_TEST_APK_LOG"
case ${1:-} in
	update) exit 0 ;;
	upgrade) exit "${DC1_TEST_UPGRADE_RC:-1}" ;;
	version)
		[ "$2" = -t ] || exit 2
		case "$3:$4" in
			*9-r0*) exit 2 ;;
			1-r0:2-r0) echo '<' ;;
			2-r0:1-r0) echo '>' ;;
			*) [ "$3" = "$4" ] || exit 2; echo '=' ;;
		esac ;;
	*) exit 2 ;;
esac
EOF
chmod +x "$TMP/bin/apk"

# Simulate offline until a local release is prepared. Check that both
# downloads are bounded without ever contacting a server.
cat >"$TMP/bin/curl" <<'EOF'
#!/bin/sh
set -eu
while [ "$#" -gt 1 ]; do
	case "$1" in
		--connect-timeout) connect=$2; shift ;;
		--max-time) total=$2; shift ;;
		-o) out=$2; shift ;;
	esac
	shift
done
[ "$connect" -gt 0 ] && [ "$total" -gt 0 ] || exit 1
cp "$DC1_TEST_RELEASE/${1##*/}" "$out"
EOF
chmod +x "$TMP/bin/curl"

state="$TMP/var/update-state"
run_update() {
	DC1_RUN_DIR="$TMP" DC1_VAR_DIR="$TMP/var" \
	DC1_UPDATE_STATE="${test_state:-$state}" \
	DC1_LOCAL_KERNEL_PENDING="$TMP/var/local-kernel/pending.json" \
	DC1_VERSION_CMP="apk version -t" \
	DC1_APK_DB="$TMP/installed" \
	DC1_TEST_RELEASE="$TMP/release" \
	DC1_TEST_APK_LOG="$TMP/apk.log" \
	DC1_UPDATE_RETRY_SLEEP=0 \
	PATH="$TMP/bin:/bin:/usr/bin" \
		sh "$UPDATE" "$@" 2>"$TMP/diagnostic"
}

echo "-- opt-out marker prevents every apk action"
: >"$TMP/apk.log"
: >"$TMP/var/no-auto-update"
run_update
[ ! -s "$TMP/apk.log" ] || fail "apk ran despite no-auto-update"
[ ! -e "$TMP/var/update-state" ] || fail "disabled run rewrote update state"

echo "-- failed upgrade is recorded as failed even when parity also fails"
rm -f "$TMP/var/no-auto-update"
if run_update; then
	fail "failed apk upgrade returned success"
fi
grep -qx 'update' "$TMP/apk.log" || fail "apk update was not attempted"
grep -qx 'upgrade' "$TMP/apk.log" || fail "apk upgrade was not attempted"
grep -qx 'apk_upgrade=no' "$TMP/var/update-state" ||
	fail "state did not record the failed upgrade"
grep -qx 'parity_behind=unknown' "$TMP/var/update-state" ||
	fail "state did not record unavailable parity"

echo "-- --cron: opted out exits 75 (retry hourly) without apk"
: >"$TMP/apk.log"
: >"$TMP/var/no-auto-update"
rc=0; run_update --cron || rc=$?
[ "$rc" -eq 75 ] || fail "--cron opt-out returned $rc, not 75"
[ ! -s "$TMP/apk.log" ] || fail "--cron ran apk despite no-auto-update"
rm -f "$TMP/var/no-auto-update"

echo "-- --cron: a pending local-kernel transaction defers without apk"
mkdir -p "$TMP/var/local-kernel"
: >"$TMP/var/local-kernel/pending.json"
rc=0; run_update --cron || rc=$?
[ "$rc" -eq 75 ] || fail "--cron with a pending kernel returned $rc"
[ ! -s "$TMP/apk.log" ] || fail "--cron ran apk during a local-kernel transaction"
rc=0; run_update || rc=$?
[ "$rc" -eq 75 ] || fail "manual update with a pending kernel returned $rc"
[ ! -s "$TMP/apk.log" ] || fail "manual update ran apk during a local-kernel transaction"
rm -f "$TMP/var/local-kernel/pending.json"

touch "$TMP/dc1-boot-sync.pending"
rc=0; run_update --cron || rc=$?
[ "$rc" -eq 75 ] && [ ! -s "$TMP/apk.log" ] || fail "upgraded over a pending slot"
rm "$TMP/dc1-boot-sync.pending"

echo "-- signed-style index, exact match, atomic state replacement"
mkdir "$TMP/release"
for name in linux-dc1 linux-dc1-modules dc1-base dc1-audio eudev eudev-libs \
	eudev-openrc eudev-hwids plasma-nm plasma-keyboard plasma-mobile dc1-desktop; do
	printf 'P:%s\nV:1-r0\n\n' "$name"
done >"$TMP/installed"
cp "$TMP/installed" "$TMP/release/APKINDEX"

# Match sign-apkindex.sh's two gzip members, using a dummy signature
# (one tar header and one data block, no end markers). apk handles trust.
make_release() (
	cd "$TMP/release"
	echo dummy >.SIGN.RSA.dc1-apk.rsa.pub
	tar -cf signature.tar .SIGN.RSA.dc1-apk.rsa.pub
	dd if=signature.tar bs=512 count=2 2>/dev/null | gzip -c >APKINDEX.tar.gz
	tar -czf - APKINDEX >>APKINDEX.tar.gz
	sha256sum APKINDEX.tar.gz >SHA256SUMS
)
assert_state() {
	grep -Fqx "$1" "$state" || fail "missing state: $1"
}
make_release
ln "$state" "$TMP/old-state"
export DC1_TEST_UPGRADE_RC=0
run_update --cron
grep -qx 'apk_upgrade=no' "$TMP/old-state" || fail "previous state overwritten in place"
assert_state apk_upgrade=yes
assert_state parity_behind=0
assert_state parity_newer=0
assert_state parity_unknown=0
[ "$(grep -c '(in sync)' "$state")" -eq 12 ] || fail "did not compare all runtime packages"
grep -Fq 'parity: in sync with the release' "$TMP/diagnostic" || fail "missing sync report"

check_divergence() {
	make_release
	run_update
	! grep -Fq 'parity: in sync with the release' "$TMP/diagnostic" || fail "false sync report"
	assert_state "parity_behind=$1"
	assert_state "parity_newer=$2"
	assert_state "parity_unknown=$3"
}

echo "-- newer, behind, uninstalled and multiple candidates"
sed '/^P:dc1-base$/,/^$/d' "$TMP/release/APKINDEX" >"$TMP/installed"
printf 'P:dc1-base\nV:2-r0\n\n' >>"$TMP/installed"
check_divergence 0 1 0
assert_state 'dc1-base: 2-r0 (newer than release)'
sed '/^P:dc1-audio$/,/^$/d' "$TMP/release/APKINDEX" >"$TMP/installed"
printf 'P:dc1-base\nV:2-r0\n\n' >>"$TMP/release/APKINDEX"
check_divergence 2 0 0
assert_state 'dc1-base: 1-r0 -> 2-r0'
assert_state 'dc1-audio: not installed'

echo "-- missing candidate, failed version comparisons and unreadable database"
cp "$TMP/installed" "$TMP/release/APKINDEX"
printf 'P:dc1-audio\nV:1-r0\n\n' >>"$TMP/installed"
check_divergence unknown 0 1
assert_state 'dc1-audio: absent from release index'
printf 'P:dc1-audio\nV:9-r0\n\n' >>"$TMP/release/APKINDEX"
check_divergence unknown 0 1
assert_state 'dc1-audio: 1-r0 vs 9-r0 (incomparable)'
printf 'P:dc1-audio\nV:1-r0\n\n' >>"$TMP/release/APKINDEX"
check_divergence unknown 0 1
assert_state 'dc1-audio: cannot determine release version'
mv "$TMP/installed" "$TMP/release/APKINDEX"
check_divergence unknown 0 12

echo "-- reporting errors preserve the upgrade result"
echo corruption >>"$TMP/release/APKINDEX.tar.gz"
run_update
assert_state parity_behind=unknown
grep -q 'does not match SHA256SUMS' "$TMP/diagnostic" || fail "index hash not checked"
test_state="$TMP/missing/update-state" run_update
grep -q 'cannot save update state' "$TMP/diagnostic" || fail "missing write failure diagnostic"

echo "-- --cron: offline (every apk update fails) skips the upgrade"
: >"$TMP/apk.log"
printf '#!/bin/sh\necho "$*" >>"$DC1_TEST_APK_LOG"\nexit 1\n' >"$TMP/bin/apk"
rm -f "$TMP/var/update-state"
rc=0; run_update --cron || rc=$?
[ "$rc" -eq 75 ] || fail "--cron offline returned $rc"
[ "$(grep -cx update "$TMP/apk.log")" -eq 3 ] || fail "apk update was not retried 3x"
! grep -qx upgrade "$TMP/apk.log" || fail "--cron upgraded with no refreshed index"
[ ! -e "$TMP/var/update-state" ] || fail "--cron offline rewrote update state"

echo "-- a manual run keeps the partial-refresh tolerance"
: >"$TMP/apk.log"
run_update || :
grep -qx upgrade "$TMP/apk.log" || fail "manual run skipped the upgrade"

echo "-- unknown arguments are refused before apk"
: >"$TMP/apk.log"
rc=0; run_update --now || rc=$?
[ "$rc" -eq 2 ] || fail "unknown argument returned $rc"
[ ! -s "$TMP/apk.log" ] || fail "unknown argument ran apk"

echo "dc1-update tests passed"
