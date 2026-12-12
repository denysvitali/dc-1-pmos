#!/bin/sh
# Synthetic LK rings, OpenRC tree, VBUS and shutdown intent. No live I/O.
set -eu
base=$(CDPATH= cd -- "$(dirname -- "$0")/../../aports/dc1-base" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "boot mode: $*" >&2; exit 1; }
DC1_BOOT_MODE_LIB=1
. "$base/dc1-boot-mode"
state=$tmp/state
run=$tmp/run
levels=$tmp/levels
initdir=$tmp/init
online=$tmp/online
openrc=$tmp/openrc
libexec=$tmp/lib
powerkey=$tmp/key
mkdir -p "$state" "$run/openrc" "$levels/dc1-charging" "$levels/boot" "$levels/sysinit" "$initdir" "$libexec"
ln -s /etc/init.d/udev "$levels/sysinit/udev"
ln -s /etc/init.d/localmount "$levels/boot/localmount"
for svc in dc1-charging-monitor dc1-rtcsync dc1-battery-state; do
	touch "$initdir/$svc"
	ln -s "/etc/init.d/$svc" "$levels/dc1-charging/$svc"
done
touch "$powerkey" "$libexec/dc1-charging-monitor" "$libexec/dc1-poweroff"
chmod +x "$powerkey" "$initdir"/* "$libexec"/*
cat >"$openrc" <<'SH'
#!/bin/sh
[ "$*" = "--override dc1-charging" ] || exit 1
echo "$*" >> "$FAKE_RUN/overrides"
[ ! -e "$FAKE_RUN/refuse" ]
SH
export FAKE_RUN=$run
chmod +x "$openrc"
read_ring() { cat "$tmp/ring"; }
date() { echo 1797086717; }
sleep() {
	[ "$1" = 1 ] || fail "unexpected delay"
	echo tick >>"$tmp/delay"
	if [ -e "$tmp/late" ]; then echo 1 >"$online"; fi
}
ring() { printf 'BOOT_REASON: 1\000junk\r\n[LK] BOOT_REASON: %s\r\njump to linux kernel 64Bit\000' "$1" >"$tmp/ring"; }
normal() { if decide; then fail "expected normal ($1)"; fi; }
charging() { decide || fail "expected charging ($1)"; }
flag=$state/poweroff-clean
echo 1 >"$online"
ring 1
normal unprovisioned
touch "$state/first-boot-apps-done"
charging authoritative
for gate in no-charging-mode boot-sync-attempted local-kernel/pending.json; do
	mkdir -p "$state/local-kernel"
	touch "$state/$gate"
	normal "$gate"
	rm "$state/$gate"
done
echo 1797086716 >"$flag"
for reason in 3 4 5; do ring "$reason"; normal "reset $reason"; done
[ -f "$flag" ] || fail "predicate consumed flag"
for reason in 0 2 8 10 11 99 invalid; do ring "$reason"; charging "fallback $reason"; done
for stamp in garbage -1 0 01797086717 1797086718 1796481917 9999999999999999999999; do
	echo "$stamp" >"$flag"
	normal "invalid flag $stamp"
done
echo 1796481918 >"$flag"
charging "just under seven days"
rm "$flag"
for reason in 0 2 8 10 11 1invalid invalid; do ring "$reason"; normal "no flag $reason"; done
echo 'BOOT_REASON: 1' >"$tmp/ring"
normal incomplete
printf 'jump to linux kernel 64Bit\nBOOT_REASON: 1\n' >"$tmp/ring"
normal stale
rm "$tmp/ring"
read_ring() { cat "$tmp/ring" 2>/dev/null || :; }
normal unreadable
echo 1797086717 >"$flag"
charging unreadable
ring 3
echo 0 >"$online"
normal watchdog
[ ! -f "$tmp/delay" ] || fail "normal boot waited"
ring 1
normal offline
[ "$(wc -l <"$tmp/delay")" -eq 3 ] || fail "unbounded wait"
touch "$tmp/late"
charging late
[ "$(wc -l <"$tmp/delay")" -eq 4 ] || fail "did not recheck VBUS"

# An explicit override or unsafe runlevel must always win over a charger.
charging_ready || fail "missing prerequisites"
for conflict in "$run/openrc/krunlevel" "$levels/dc1-charging/sshd" "$levels/boot/networkmanager"; do
	touch "$conflict"
	! charging_ready || fail "accepted $conflict"
	rm "$conflict"
done
ln -s /etc/init.d/sshd "$levels/boot/syslog"
! charging_ready || fail "accepted redirected syslog"
rm "$levels/boot/syslog"
ln -s /etc/init.d/custom "$levels/sysinit/custom"
! charging_ready || fail "accepted unexpected shared service"
rm "$levels/sysinit/custom"
chmod -x "$powerkey"
! charging_ready || fail "missing key reader"
chmod +x "$powerkey"

RC_RUNLEVEL=default
select_mode
[ -e "$flag" ] || fail "service start outside boot consumed flag"
RC_RUNLEVEL=boot
select_mode
[ ! -e "$flag" ] && [ -f "$run/dc1-charging-mode" ] || fail "incorrect charge selection"
select_mode
[ "$(wc -l <"$run/overrides")" -eq 1 ] || fail "ran selector twice"
rmdir "$run/dc1-boot-selected"
rm "$run/dc1-charging-mode"
touch "$run/refuse"
! select_mode || fail "ignored failed override"
[ ! -e "$run/dc1-charging-mode" ] || fail "left marker on normal boot"
rmdir "$run/dc1-boot-selected"
echo 1797086717 >"$flag"
ring 5
select_mode
[ ! -f "$flag" ] || fail "normal boot did not consume flag"

# BusyBox takes the shutdown runlevel for both actions. The volatile
# poweroff request must be explicit and must reach the shutdown stop hook.
shutdown_intent poweroff
finish_shutdown
[ ! -e "$flag" ] || fail "service stop recorded poweroff"
RC_RUNLEVEL=shutdown RC_GOINGDOWN=YES
finish_shutdown
[ "$(cat "$flag")" = 1797086717 ] || fail "poweroff missing"
for verb in reboot halt kexec; do
	shutdown_intent poweroff
	shutdown_intent "$verb"
	finish_shutdown
	[ ! -e "$flag" ] || fail "recorded $verb"
done
shutdown_intent poweroff
RC_REBOOT=YES finish_shutdown
[ ! -e "$flag" ] || fail "recorded explicit reboot"
echo bad > "$run/dc1-poweroff-requested"
finish_shutdown
[ ! -e "$flag" ] || fail "accepted invalid intent"

# The shared boot runlevel must skip both GPU setup and USB networking.
for svc in dc1-gpu dc1-usb-gadget; do
	sed "s|/run/dc1-charging-mode|$run/dc1-charging-mode|g" "$base/$svc.initd" >"$tmp/service"
	touch "$run/dc1-charging-mode"
	( . "$tmp/service"; ebegin() { exit 1; }; start ) || fail "$svc started during charging"
done
echo "OpenRC charging selection and clean shutdown tests passed"
