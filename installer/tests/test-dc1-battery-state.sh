#!/bin/sh
# Offline tests for dc1-battery-state's clean-reboot persistence contract.
# No root, device, systemd or network required.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
HELPER="$HERE/../../aports/dc1-base/dc1-battery-state"

fail() { echo "dc1-battery-state test failed: $*" >&2; exit 1; }
[ -r "$HELPER" ] || fail "missing helper: $HELPER"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fg=$tmp/fg
state=$tmp/var/battery-charge
mkdir -p "$fg" "$tmp/var" "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/logger"
chmod +x "$tmp/bin/logger"
PATH="$tmp/bin:$PATH"
export PATH
printf '%s\n' 8000000 >"$fg/charge_full_design"
printf '%s\n' 6123456 >"$fg/charge_now"

run_helper() {
	DC1_BATTERY_STATE="$state" DC1_FG_DIR="$fg" DC1_NOW="$1" \
		DC1_MAX_AGE=${3:-600} sh "$HELPER" "$2"
}

echo "-- record and valid restore"
run_helper 1700000000 record
[ "$(cat "$state")" = "v1 1700000000 6123456" ] ||
	fail "record format/value mismatch"
printf '%s\n' 1000000 >"$fg/charge_now"
run_helper 1700000060 restore
[ "$(cat "$fg/charge_now")" = 6123456 ] || fail "valid state was not restored"
[ ! -e "$state" ] || fail "valid state was not consumed"

echo "-- ten-minute boundary"
printf '%s\n' 'v1 1700000000 5000000' >"$state"
printf '%s\n' 1000000 >"$fg/charge_now"
run_helper 1700000600 restore
[ "$(cat "$fg/charge_now")" = 5000000 ] || fail "MAX_AGE boundary was refused"
[ ! -e "$state" ] || fail "boundary state was not consumed"

echo "-- stale, future, corrupt and out-of-range records fail closed"
for scenario in stale future corrupt overfull trailing nondecimal; do
	printf '%s\n' 2222222 >"$fg/charge_now"
	case $scenario in
	nondecimal) printf '%s\n' 'v1 01700000008 5000000' >"$state"; now=1700000009 ;;
	stale)    printf '%s\n' 'v1 1700000000 6000000' >"$state"; now=1700000601 ;;
	future)   printf '%s\n' 'v1 1700000100 6000000' >"$state"; now=1700000000 ;;
	corrupt)  printf '%s\n' 'v1 yesterday much' >"$state"; now=1700000000 ;;
	overfull) printf '%s\n' 'v1 1700000000 8000001' >"$state"; now=1700000001 ;;
	trailing) printf '%s\n' 'v1 1700000000 6000000 junk' >"$state"; now=1700000001 ;;
	esac
	run_helper "$now" restore
	[ "$(cat "$fg/charge_now")" = 2222222 ] ||
		fail "$scenario state changed the charge anchor"
	[ ! -e "$state" ] || fail "$scenario state was not consumed"
done

echo "-- an overridden age limit may not extend the ten-minute window"
echo 'v1 1700000000 5000000' >"$state"
run_helper 1700000601 restore 900
[ "$(cat "$fg/charge_now")" = 2222222 ] || fail "over-age state changed the charge anchor"
[ ! -e "$state" ] || fail "over-age state was not consumed"

echo "-- a record that cannot be removed must not be applied"
mkdir "$tmp/read-only"
printf '#!/bin/sh\nexit 1\n' >"$tmp/read-only/rm"
chmod +x "$tmp/read-only/rm"
echo 'v1 1700000000 5000000' >"$state"
( PATH="$tmp/read-only:$PATH"; run_helper 1700000010 restore )
[ -e "$state" ] || fail "failed to simulate read-only state"
[ "$(cat "$fg/charge_now")" = 2222222 ] || fail "restored a reusable anchor"
rm "$state"

echo "-- invalid live values are not recorded"
printf '%s\n' 8000001 >"$fg/charge_now"
run_helper 1700000000 record
[ ! -e "$state" ] || fail "overfull live value was recorded"
echo 0 >"$fg/charge_now"
echo 0 >"$fg/charge_full_design"
run_helper 1700000000 record
[ ! -e "$state" ] || fail "invalid design capacity was recorded"

echo "-- OpenRC records only on shutdown and restores in either boot mode"
cat >"$tmp/helper" <<'EOF'
#!/bin/sh
echo "$*" >>"$CALLS"
exec sh "$HELPER" "$@"
EOF
chmod +x "$tmp/helper"
(
	. "$HELPER.initd"
	battery_helper=$tmp/helper
	export HELPER CALLS="$tmp/calls" DC1_BATTERY_STATE="$state" DC1_FG_DIR="$fg"
	export DC1_MAX_AGE=600
	ebegin() { :; }
	eend() { return "$1"; }
	need() { :; }
	before() { printf '%s\n' "$@"; }
	depend | grep -qx dc1-rtcsync || fail "gauge did not precede the software clock floor"
	echo 8000000 >"$fg/charge_full_design"
	RC_RUNLEVEL=dc1-charging RC_GOINGDOWN=NO stop
	RC_RUNLEVEL=shutdown RC_GOINGDOWN=NO stop
	RC_RUNLEVEL=default RC_GOINGDOWN=YES stop
	[ ! -e "$CALLS" ] || fail "ordinary stop requested a battery record"
	for next_level in default dc1-charging; do
		case $next_level in
			default) RC_REBOOT=YES ;;
			dc1-charging) RC_REBOOT=NO ;;
		esac
		: >"$CALLS"
		echo 4000000 >"$fg/charge_now"
		export DC1_NOW=1700000000
		RC_RUNLEVEL=shutdown RC_GOINGDOWN=YES stop
		[ "$(cat "$state")" = 'v1 1700000000 4000000' ] || fail "shutdown lost the anchor"
		echo 3000000 >"$fg/charge_now"
		export DC1_NOW=1700000010
		RC_RUNLEVEL=$next_level RC_GOINGDOWN=NO start
		[ "$(cat "$CALLS")" = "$(printf 'record\nrestore')" ] || fail "$next_level hooks"
		[ "$(cat "$fg/charge_now")" = 4000000 ] || fail "$next_level lost the anchor"
		[ ! -e "$state" ] || fail "$next_level reused the anchor"
	done
)

echo "-- usage"
rc=0
sh "$HELPER" nope >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "bad action exited $rc, want 2"

echo "dc1-battery-state tests passed"
