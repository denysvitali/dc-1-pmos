#!/bin/sh
# Offline tests for the strictly allowlisted Charging Profile backend.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HELPER="$HERE/../../aports/dc1-base/dc1-owner-settings"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "dc1-owner-settings test failed: $*" >&2; exit 1; }

mkdir -p "$TMP/var" "$TMP/default"
printf '3150000\n' >"$TMP/constant_charge_current"
cat >"$TMP/rc-update" <<'EOF'
#!/bin/sh
set -eu
cd "$DC1_TEST_DIR"
printf '%s\n' "${0##*/} $*" >>openrc.log
[ ! -f "fail-$1" ] || exit 1
case "${0##*/} $*" in
"rc-update add dc1-sleep-on-blank default") ln -s ../service default/dc1-sleep-on-blank ;;
"rc-update del dc1-sleep-on-blank default") rm default/dc1-sleep-on-blank ;;
"rc-service dc1-sleep-on-blank start")
	[ -f var/enable-auto-suspend ] && [ -L default/dc1-sleep-on-blank ] || exit 2
	[ ! -f fail-start ] ;;
"rc-service dc1-sleep-on-blank stop")
	[ ! -e var/enable-auto-suspend ] || exit 2
	[ ! -f fail-stop ] ;;
*) exit 2 ;;
esac
EOF
chmod +x "$TMP/rc-update"
ln -s rc-update "$TMP/rc-service"
export DC1_TEST_DIR="$TMP"

DC1_OWNER_SETTINGS_LIB=1 \
DC1_OWNER_VAR_DIR="$TMP/var" \
DC1_OWNER_CHARGE_CURRENT="$TMP/constant_charge_current" \
DC1_OWNER_RC_UPDATE="$TMP/rc-update" \
DC1_OWNER_RC_SERVICE="$TMP/rc-service" \
DC1_OWNER_DEFAULT_RUNLEVEL="$TMP/default" \
	. "$HELPER"

status_value() {
	cmd_status | awk -F= -v key="$1" '$1 == key { print $2; exit }'
}

echo "-- status maps opt-out markers to positive UI states"
[ "$(status_value charge_current)" = 3150000 ] || fail "wrong charge current"
[ "$(status_value charging_mode)" = on ] || fail "charging mode default is not on"
[ "$(status_value auto_update)" = on ] || fail "auto-update default is not on"
[ "$(status_value auto_suspend)" = off ] || fail "automatic sleep must be opt-in"

echo "-- exact charge-current allowlist and readback"
set_charge_current 2000000
[ "$(cat "$TMP/constant_charge_current")" = 2000000 ] || fail "2 A write failed"
set_charge_current 3150000
[ "$(cat "$TMP/constant_charge_current")" = 3150000 ] || fail "3.15 A write failed"
! set_charge_current 3150001 >/dev/null 2>&1 || fail "out-of-policy current accepted"
! set_charge_current '3150000;reboot' >/dev/null 2>&1 || fail "non-numeric current accepted"

echo "-- marker mutations are idempotent and leave no staging files"
set_feature charging-mode off
[ -f "$TMP/var/no-charging-mode" ] || fail "charging-mode opt-out missing"
[ "$(status_value charging_mode)" = off ] || fail "charging-mode status did not change"
set_feature charging-mode off
set_feature charging-mode on
[ ! -e "$TMP/var/no-charging-mode" ] || fail "charging-mode opt-out not removed"

set_feature auto-update off
[ -f "$TMP/var/no-auto-update" ] || fail "auto-update opt-out missing"
[ "$(status_value auto_update)" = off ] || fail "auto-update status did not change"
set_feature auto-update on
[ ! -e "$TMP/var/no-auto-update" ] || fail "auto-update opt-out not removed"
[ -z "$(find "$TMP/var" -name '.*.tmp.*' -print -quit)" ] ||
	fail "temporary marker file was left behind"

echo "-- automatic sleep applies the marker and service together without reboot"
link="$TMP/default/dc1-sleep-on-blank"
opt_in_file="$TMP/var/enable-auto-suspend"
touch "$opt_in_file"
[ "$(status_value auto_suspend)" = off ] || fail "restored marker enabled automatic sleep"
[ ! -e "$TMP/openrc.log" ] || fail "status changed the service"
rm "$opt_in_file"
set_auto_suspend on
[ "$(status_value auto_suspend)" = on ] || fail "automatic sleep opt-in missing"
set_auto_suspend on
[ "$(tail -n 1 "$TMP/openrc.log")" = 'rc-service dc1-sleep-on-blank start' ] ||
	fail "automatic sleep did not start its helper"
set_auto_suspend off
[ "$(status_value auto_suspend)" = off ] || fail "automatic sleep opt-in not removed"
[ ! -L "$link" ] || fail "service still in default runlevel"
set_auto_suspend off
[ "$(tail -n 1 "$TMP/openrc.log")" = 'rc-service dc1-sleep-on-blank stop' ] ||
	fail "automatic sleep did not stop its helper"

echo "-- failed service start rolls back a new opt-in, preserving an existing choice"
touch "$TMP/fail-add"
! set_auto_suspend on >/dev/null 2>&1 || fail "failed enable reported success"
[ ! -e "$opt_in_file" ] || fail "failed enable left the marker"
rm "$TMP/fail-add"
touch "$TMP/fail-start"
! set_auto_suspend on >/dev/null 2>&1 || fail "failed start reported success"
[ ! -e "$opt_in_file" ] && [ ! -L "$link" ] || fail "failed start left a new opt-in"
rm "$TMP/fail-start"
set_auto_suspend on
touch "$TMP/fail-start"
! set_auto_suspend on >/dev/null 2>&1 || fail "failed repeat start reported success"
[ "$(status_value auto_suspend)" = on ] || fail "failed start removed the prior choice"
rm "$TMP/fail-start"
touch "$TMP/fail-stop"
! set_auto_suspend off >/dev/null 2>&1 || fail "failed stop reported success"
[ ! -e "$opt_in_file" ] && [ ! -L "$link" ] || fail "failed stop retained sleep authorization"
rm "$TMP/fail-stop"
set_auto_suspend on
touch "$TMP/fail-del"
! set_auto_suspend off >/dev/null 2>&1 || fail "failed disable reported success"
[ ! -e "$opt_in_file" ] || fail "failed disable retained sleep authorization"
rm "$TMP/fail-del"
set_auto_suspend off

echo "-- unknown commands and states fail closed"
! set_feature suspend on >/dev/null 2>&1 || fail "unknown feature accepted"
! set_feature auto-update maybe >/dev/null 2>&1 || fail "unknown state accepted"
before=$(cat "$TMP/openrc.log")
! set_auto_suspend maybe >/dev/null 2>&1 || fail "unknown automatic sleep state accepted"
[ "$(status_value auto_suspend)" = off ] || fail "invalid state changed the marker"
[ "$(cat "$TMP/openrc.log")" = "$before" ] || fail "invalid state controlled a service"

echo "dc1-owner-settings tests passed"
