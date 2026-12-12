#!/bin/sh
# No real RTC, alarm, time, stamp or system log access.
set -eu
base=$(CDPATH= cd -- "$(dirname -- "$0")/../../aports/dc1-base" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
. "$base/dc1-rtcsync.initd"
rtc_class=$tmp
rtc_lock=$tmp/rtc.lock
external_dev=$tmp/rtc1
alarm_dev=$tmp/rtc0
mkdir -p "$external_dev" "$alarm_dev/device/power"
echo 'rtc-s35390a 8-0030' >"$external_dev/name"
echo 'mt6397-rtc mt6358-rtc' >"$alarm_dev/name"
echo enabled >"$alarm_dev/device/power/wakeup"
echo '[-2208988800,1830297599]' >"$alarm_dev/range"
echo 3570402079 >"$alarm_dev/since_epoch"
: >"$alarm_dev/wakealarm"
now=1797086717
leap=Normal
chronyc() { echo "Leap status     : $leap"; }
date() { echo "$now"; }
logger() { echo "$*" >>"$tmp/warnings"; }
save_stamp() { :; }
hwclock() {
	[ "$1 $2 $3" = "-u -w -f" ] || exit 1
	echo "$4" >>"$tmp/writes"
	if [ "$4" = /dev/rtc0 ] && [ ! -f "$tmp/stuck" ]; then
		echo "$now" >"$alarm_dev/since_epoch"
	fi
}
check() {
	: >"$tmp/writes"
	sync_clocks || :
	actual=$(tr '\n' ' ' <"$tmp/writes")
	[ "${actual% }" = "$1" ] || { echo "wanted '$1' but wrote '$actual'" >&2; exit 1; }
}
leap='Not synchronised'
check ''
leap=Normal
check '/dev/rtc1 /dev/rtc0'
check /dev/rtc1
echo 1600000000 >"$alarm_dev/since_epoch"
for alarm in 0 1797086900; do
	echo "$alarm" >"$alarm_dev/wakealarm"
	check /dev/rtc1
done
rm "$alarm_dev/wakealarm"
check /dev/rtc1 2>/dev/null
: >"$alarm_dev/wakealarm"
echo disabled >"$alarm_dev/device/power/wakeup"
check /dev/rtc1
echo enabled >"$alarm_dev/device/power/wakeup"
now=1830297600 check /dev/rtc1
now=946684800 check /dev/rtc1
mkdir "$tmp/rtc2"
cp "$alarm_dev/name" "$tmp/rtc2/name"
check /dev/rtc1
rm "$tmp/rtc2/name"
( flock -n 8; check /dev/rtc1 ) 8>"$rtc_lock"
echo 'other' >"$external_dev/name"
touch "$tmp/stuck"
check /dev/rtc0
grep -q 'PMIC clock synchronization failed' "$tmp/warnings"
rm "$tmp/stuck"
check /dev/rtc0
check ''
echo "RTC synchronization tests passed"
