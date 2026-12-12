#!/bin/sh
# Fake OpenRC state, sysfs, helper processes and shutdown requests only.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BASE="$HERE/../../aports/dc1-base"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "charging monitor test failed: $*" >&2; exit 1; }

# Exercise the DRM helper's real admission check in isolation. Never call
# its main function, even when the synthetic charging state is valid.
cat >"$tmp/guard.c" <<'EOF'
#define main display_main
#include "dc1-charging-display.c"
#undef main
int main(int argc, char **argv) {
	return !(argc == 3 && charging_boot(argv[1], argv[2]));
}
EOF
# shellcheck disable=SC2046
${CC:-cc} -Wall -Wextra -Werror -I"$BASE" $(pkg-config --cflags libdrm) \
	-o "$tmp/guard" "$tmp/guard.c" $(pkg-config --libs libdrm)
guard() { "$tmp/guard" "$tmp/marker" "$tmp/level"; }
printf dc1-charging >"$tmp/level"
! guard || fail "display accepted a missing marker"
: >"$tmp/marker"
guard || fail "display refused a charging runlevel without a newline"
echo dc1-charging >"$tmp/level"
guard || fail "display refused a charging runlevel with a newline"
echo default >"$tmp/level"
! guard || fail "display allowed in default"

sed "s|/run/dc1-charging-mode|$tmp/marker|g" "$BASE/dc1-charging-monitor.initd" >"$tmp/initd"
(
	. "$tmp/initd"
	eerror() { :; }
	RC_RUNLEVEL=default
	! start_pre || fail "service allowed in default"
	RC_RUNLEVEL=dc1-charging
	start_pre || fail "service refused charging runlevel"
	rm "$tmp/marker"
	! start_pre || fail "service allowed without marker"
)

cat >"$tmp/display" <<'EOF'
#!/bin/sh
echo "$$ $*" >>"$D/display"
if [ "$SCENARIO" = unplug ]; then exit 1; fi
exec sleep 30
EOF
# Exercise the actual evdev reader with a release event followed by EOF,
# then a press on the next attempt. Only fixture directories are visible.
${CC:-cc} -Wall -Wextra -Werror -o "$tmp/reader" "$BASE/dc1-pwrkey.c"
python3 - "$tmp" <<'PY'
from pathlib import Path
import struct
import sys
for name, value in (("released", 0), ("pressed", 1)):
    directory = Path(sys.argv[1]) / name
    directory.mkdir()
    (directory / "event0").write_bytes(struct.pack("llHHi", 0, 0, 1, 116, value))
PY
cat >"$tmp/key" <<'EOF'
#!/bin/sh
echo "$$" >>"$D/key"
if [ "$SCENARIO" = key ]; then
	dir=${0%/*}
	if [ ! -e "$D/retried" ]; then
		: >"$D/retried"
		export DC1_INPUT_DIR=$dir/released
	else
		export DC1_INPUT_DIR=$dir/pressed
	fi
	exec "$dir/reader" >"$D/reader.out" 2>"$D/reader.err"
fi
exec sleep 30
EOF
cat >"$tmp/request" <<'EOF'
#!/bin/sh
echo "${0##*/} $TICK" >>"$D/actions"
EOF
chmod +x "$tmp/display" "$tmp/key" "$tmp/request"
ln -s request "$tmp/poweroff"
ln -s request "$tmp/reboot"

cat >"$tmp/run" <<'EOF'
#!/bin/sh
set -eu
DC1_CHARGING_MONITOR_LIB=1
. "$1"
MARKER=$D/marker
SOFTLEVEL=$D/level
ONLINE=$D/online
BACKLIGHT=$D/lights
DISPLAY_OFF=$2/display
PWRKEY=$2/key
POWEROFF=$2/poweroff
REBOOT=$2/reboot
log() { echo "$*" >>"$D/log"; }
export TICK=0
sleep() {
	[ "$1" = 1 ] || exit 2
	TICK=$((TICK + 1))
	[ "$TICK" -le 30 ] || exit 2
	command sleep 0.02
	case "$SCENARIO:$TICK" in
		unplug:6) echo 1 >"$ONLINE" ;;
		unplug:10) rm "$ONLINE" ;;
		unplug:14) printf 0 >"$ONLINE" ;;
		unplug:18) echo unknown >"$ONLINE" ;;
		unplug:22) printf '0\n1\n' >"$ONLINE" ;;
		unplug:*) echo 0 >"$ONLINE" ;;
		key:1) printf dc1-charging >"$SOFTLEVEL" ;;
		level:4) echo default >"$SOFTLEVEL" ;;
		marker:4) rm "$MARKER" ;;
		stop:4) kill -TERM "$$" ;;
		unreadable:10) rm "$MARKER" ;;
	esac
}
monitor
EOF

run_case() {
	SCENARIO=$1
	D="$tmp/case-$1"
	export SCENARIO D
	mkdir -p "$D/lights/white" "$D/lights/amber"
	for light in "$D/lights"/*; do
		echo 0 >"$light/bl_power"
		echo 42 >"$light/brightness"
	done
	echo 1 >"$D/online"
	echo dc1-charging >"$D/level"
	: >"$D/marker"
	case "$1" in
		missing) rm "$D/marker" ;;
		default) echo default >"$D/level" ;;
		key) echo boot >"$D/level" ;;
		unplug) echo 0 >"$D/online" ;;
		unreadable) rm "$D/online" ;;
	esac
	result=0
	sh "$tmp/run" "$BASE/dc1-charging-monitor" "$tmp" || result=$?
	case "$1" in
		missing|default)
			[ "$result" = 1 ] || fail "$1 was allowed"
			for f in key display actions log; do
				[ ! -e "$D/$f" ] || fail "$1 caused $f"
			done
			expected=0 ;;
		*)
			[ "$result" = 0 ] || fail "$1 exited $result"
			[ "$(wc -l <"$D/display")" -eq 1 ] || fail "$1 display count"
			grep -q ' --off$' "$D/display" || fail "$1 display argument"
			for pid in $(awk '{print $1}' "$D/key" "$D/display"); do
				! kill -0 "$pid" 2>/dev/null || fail "$1 leaked helper"
			done
			expected=4 ;;
	esac
	for light in "$D/lights"/*; do
		[ "$(cat "$light/bl_power")" = "$expected" ] || fail "$1 bl_power"
		[ "$(cat "$light/brightness")" = 42 ] || fail "$1 changed brightness"
	done
}

for scenario in missing default level marker stop unreadable; do
	run_case "$scenario"
	[ ! -e "$D/actions" ] || fail "$scenario requested a shutdown"
done
run_case unplug
[ "$(cat "$D/actions")" = "poweroff 29" ] || fail "unplug debounce"
run_case key
[ "$(wc -l <"$D/key")" -eq 2 ] || fail "power-key reader did not recover"
grep -qx 'KEY_POWER pressed' "$D/reader.out" || fail "missing key press"
grep -Eq '^reboot [0-9]+$' "$D/actions" || fail "power key failed to reboot"
[ "$(wc -l <"$D/actions")" -eq 1 ] || fail "duplicate requests"
[ "$(cut -d' ' -f2 "$D/actions")" -ge 6 ] || fail "no retry backoff"
echo "charging monitor tests passed"
