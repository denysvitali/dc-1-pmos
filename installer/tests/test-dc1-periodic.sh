#!/bin/sh
# Offline tests for dc1-periodic, the hourly run-parts wrapper that runs the
# weekly DC-1 maintenance jobs (dc1-update, dc1-fstrim): the due gate, the
# runlevel and battery gates, the EX_TEMPFAIL retry, and run-parts naming.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BASE="$HERE/../../aports/dc1-base"
PERIODIC="$BASE/dc1-periodic"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "dc1-periodic test failed: $*" >&2; exit 1; }

echo "-- is_due: missing, garbage, future, fresh and week-old stamps"
(
	DC1_PERIODIC_LIB=1
	# shellcheck source=../../aports/dc1-base/dc1-periodic
	. "$PERIODIC"
	now=2000000000
	is_due "$TMP/none" "$now" || fail "missing stamp is not due"
	echo junk >"$TMP/stamp"
	is_due "$TMP/stamp" "$now" || fail "garbage stamp is not due"
	echo $((now + 3600)) >"$TMP/stamp"
	is_due "$TMP/stamp" "$now" || fail "future stamp (bad clock) is not due"
	echo $((now - 3600)) >"$TMP/stamp"
	! is_due "$TMP/stamp" "$now" || fail "an hour-old stamp is due"
	echo $((now - 604799)) >"$TMP/stamp"
	! is_due "$TMP/stamp" "$now" || fail "a stamp one second short of a week is due"
	echo $((now - 604800)) >"$TMP/stamp"
	is_due "$TMP/stamp" "$now" || fail "a week-old stamp is not due"
)

echo "-- battery_low: only a discharging battery below 30 % defers"
(
	DC1_PERIODIC_LIB=1
	DC1_POWER_SUPPLY_DIR="$TMP/ps"
	. "$PERIODIC"
	mkdir -p "$TMP/ps/bat" "$TMP/ps/usb"
	echo Battery >"$TMP/ps/bat/type"
	echo USB >"$TMP/ps/usb/type"
	echo 10 >"$TMP/ps/bat/capacity"
	echo Charging >"$TMP/ps/bat/status"
	! battery_low || fail "charging battery deferred maintenance"
	echo Discharging >"$TMP/ps/bat/status"
	battery_low || fail "discharging 10 % battery did not defer"
	echo 30 >"$TMP/ps/bat/capacity"
	! battery_low || fail "discharging 30 % battery deferred"
	rm -rf "$TMP/ps/bat"
	! battery_low || fail "no battery deferred"
)

# A fake job directory: the job records each call and exits with JOB_RC.
mkdir -p "$TMP/libexec" "$TMP/hourly" "$TMP/ps"
cat >"$TMP/libexec/dc1-update" <<'EOF'
#!/bin/sh
echo "$*" >>"$DC1_TEST_JOB_LOG"
exit "${JOB_RC:-0}"
EOF
chmod +x "$TMP/libexec/dc1-update"
cp "$PERIODIC" "$TMP/hourly/dc1-update"
cp "$PERIODIC" "$TMP/hourly/unknown-job"

run_entry() {
	DC1_PERIODIC_STAMP_DIR="$TMP/stamps" \
	DC1_PERIODIC_LOCK_DIR="$TMP" \
	DC1_PERIODIC_LIBEXEC="$TMP/libexec" \
	DC1_POWER_SUPPLY_DIR="$TMP/ps" \
	DC1_PERIODIC_NO_SYSLOG=1 \
	DC1_TEST_JOB_LOG="$TMP/job.log" \
		sh "$TMP/hourly/$1"
}

echo "-- a non-default runlevel never runs the job"
: >"$TMP/job.log"
DC1_RUNLEVEL=nonetwork run_entry dc1-update >/dev/null
[ ! -s "$TMP/job.log" ] || fail "job ran outside the default runlevel"
[ ! -e "$TMP/stamps/dc1-update.last" ] || fail "skipped run wrote a stamp"

echo "-- exit 75 retries next hour (no stamp)"
JOB_RC=75 DC1_RUNLEVEL=default run_entry dc1-update >/dev/null
grep -qx -- '--cron' "$TMP/job.log" || fail "job was not called with --cron"
[ ! -e "$TMP/stamps/dc1-update.last" ] || fail "deferred run wrote a stamp"

echo "-- a real failure still waits a week; the next hour is a no-op"
JOB_RC=1 DC1_RUNLEVEL=default run_entry dc1-update >/dev/null
[ -s "$TMP/stamps/dc1-update.last" ] || fail "finished run wrote no stamp"
: >"$TMP/job.log"
DC1_RUNLEVEL=default run_entry dc1-update >/dev/null
[ ! -s "$TMP/job.log" ] || fail "job ran again within the week"

echo "-- a week later it runs again"
echo $(($(date +%s) - 604800)) >"$TMP/stamps/dc1-update.last"
DC1_RUNLEVEL=default run_entry dc1-update >/dev/null
[ -s "$TMP/job.log" ] || fail "job did not run after a week"

echo "-- a held lock skips the run"
rm -f "$TMP/stamps/dc1-update.last"
: >"$TMP/job.log"
(
	exec 9>"$TMP/dc1-periodic-dc1-update.lock"
	flock -n 9
	DC1_RUNLEVEL=default run_entry dc1-update >/dev/null
)
[ ! -s "$TMP/job.log" ] || fail "job ran while the lock was held"

echo "-- an unknown entry name runs nothing"
DC1_RUNLEVEL=default run_entry unknown-job 2>/dev/null
[ ! -s "$TMP/job.log" ] || fail "unknown entry ran a job"

echo "-- packaging: hourly entries named for run-parts, crond enabled"
apkbuild="$BASE/APKBUILD"
grep -qF '/etc/periodic/hourly/$job' "$apkbuild" || fail "no hourly entries"
grep -q '^	for job in dc1-update dc1-fstrim; do$' "$apkbuild" ||
	fail "hourly job list drifted"
grep -q '/etc/periodic/weekly' "$apkbuild" &&
	fail "a fixed weekly slot is installed again (missed while powered off)"
# busybox run-parts only runs names made of [A-Za-z0-9_-].
for job in dc1-update dc1-fstrim; do
	case "$job" in
		*[!A-Za-z0-9_-]*) fail "run-parts would skip $job" ;;
	esac
	[ -f "$BASE/$job" ] || fail "missing /usr/libexec/$job source"
done
grep -q '^	busybox-openrc$' "$apkbuild" || fail "dc1-base lost busybox-openrc (crond init script)"
for script in "$BASE/dc1-base.post-install" "$BASE/dc1-base.post-upgrade"; do
	grep -qF 'rc-update add crond default' "$script" ||
		fail "$(basename "$script") does not enable crond"
	grep -qF '/var/lib/dc1/crond-enabled' "$script" ||
		fail "$(basename "$script") lacks the once-only crond marker"
	grep -E 'rc-update add crond (boot|sysinit)' "$script" &&
		fail "$(basename "$script") enables crond outside default" || :
done

echo "-- no maintenance job reboots or powers off"
for script in "$PERIODIC" "$BASE/dc1-update" "$BASE/dc1-fstrim"; do
	grep -v '^[[:space:]]*#' "$script" |
		grep -Eq '(^|[;&|[:space:](])(reboot|poweroff|halt|shutdown)([[:space:];)]|$)' &&
		fail "$(basename "$script") may reboot"
done

echo "dc1-periodic tests passed"
