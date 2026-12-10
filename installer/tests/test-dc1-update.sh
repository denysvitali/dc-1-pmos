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

# update succeeds immediately; upgrade fails. Any call is recorded so the
# marker test can prove the script exits before invoking apk at all.
cat >"$TMP/bin/apk" <<'EOF'
#!/bin/sh
echo "$*" >>"$DC1_TEST_APK_LOG"
case ${1:-} in
	update) exit 0 ;;
	upgrade) exit 1 ;;
	*) exit 2 ;;
esac
EOF
chmod +x "$TMP/bin/apk"

# Force the best-effort parity path to fail without touching the network.
cat >"$TMP/bin/curl" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$TMP/bin/curl"

run_update() {
	DC1_VAR_DIR="$TMP/var" \
	DC1_TEST_APK_LOG="$TMP/apk.log" \
	DC1_UPDATE_RETRY_SLEEP=0 \
	PATH="$TMP/bin:/bin:/usr/bin" \
		sh "$UPDATE" "$@" 2>/dev/null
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
rm -f "$TMP/var/local-kernel/pending.json"

echo "-- --cron: offline (every apk update fails) skips the upgrade"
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
