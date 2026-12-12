#!/bin/sh
# Exercise the actual service setup against a temporary tree without root.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
setup="$here/../setup-rootfs-services.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "rootfs services test failed: $*" >&2; exit 1; }

root=$tmp/root
mkdir -p "$root/etc/init.d" "$root/etc/user/init.d" "$root/etc/runlevels/default" \
	"$root/etc/sddm.conf.d" "$root/etc/tcb" "$root/home/dc1"
chmod 0711 "$root/etc/tcb"
echo 'dc1:x:1000:1000::/home/dc1:/bin/sh' >"$root/etc/passwd"
echo 'dc1:!:::::::' >"$root/etc/shadow"
conf=$root/etc/sddm.conf.d/10-dc1.conf
cp "$here/../../aports/dc1-desktop/sddm-dc1.conf" "$conf"
for svc in udev udev-trigger localmount dc1-boot-mode dc1-charging-monitor dc1-display-gate dc1-gpu dc1-usb-gadget \
	dbus elogind networkmanager crond dc1-audio dc1-bluetooth dc1-frontlight \
	dc1-screen-backlight dc1-rtcsync dc1-battery-state dc1-boot-sync \
	dc1-launch-boost dc1-first-boot sddm sshd hwdrivers; do
	touch "$root/etc/init.d/$svc"
done
for svc in dbus pipewire pipewire-pulse wireplumber; do
	touch "$root/etc/user/init.d/$svc"
done
chmod 755 "$root"/etc/init.d/* "$root"/etc/user/init.d/*
mkdir -p "$root/etc/runlevels/dc1-charging" "$root/usr/libexec/elogind/system-shutdown" "$root/usr/sbin"
for svc in dc1-charging-monitor dc1-rtcsync dc1-battery-state; do
	ln -s "/etc/init.d/$svc" "$root/etc/runlevels/dc1-charging/$svc"
done
for helper in dc1-boot-mode dc1-poweroff dc1-charging-monitor dc1-charging-display; do
	touch "$root/usr/libexec/$helper"
done
touch "$root/usr/sbin/dc1-pwrkey"
chmod 755 "$root"/usr/libexec/dc1-* "$root/usr/sbin/dc1-pwrkey"
ln -s ../../dc1-boot-mode "$root/usr/libexec/elogind/system-shutdown/dc1-boot-mode"
# Package hooks can create links before the builder runs.
ln -s /etc/init.d/sshd "$root/etc/runlevels/default/sshd"
mv "$root/etc/init.d/sddm" "$root/etc/init.d/display-manager"
ln -s /etc/init.d/display-manager "$root/etc/init.d/sddm"

sh "$setup" "$root"
for pair in sysinit/udev-trigger boot/dc1-boot-mode boot/dc1-display-gate default/sddm \
	default/dc1-boot-sync default/dc1-launch-boost default/crond; do
	[ "$(readlink "$root/etc/runlevels/$pair")" = "/etc/init.d/${pair##*/}" ] ||
		fail "missing $pair"
done
[ -f "$root/var/lib/dc1/crond-enabled" ] || fail "no crond marker"
[ ! -L "$root/etc/runlevels/default/sshd" ] || fail "sshd enabled before provisioning"
[ ! -L "$root/etc/runlevels/sysinit/hwdrivers" ] || fail "hwdrivers enabled"
for home in etc/skel home/dc1; do
	levels=$root/$home/.config/rc/runlevels
	for pair in boot/dbus default/pipewire default/pipewire-pulse default/wireplumber; do
		[ "$(readlink "$levels/$pair")" = "/etc/user/init.d/${pair##*/}" ] ||
			fail "missing $home user service $pair"
	done
	[ ! -L "$levels/default/dbus" ] || fail "second D-Bus in $home"
done

reject() {
	if sh "$setup" "$root" >"$tmp/log" 2>&1; then
		fail "accepted $1"
	fi
	grep -qF "$1" "$tmp/log" || { cat "$tmp/log" >&2; fail "expected $1"; }
}

ln -s /etc/init.d/networkmanager "$root/etc/runlevels/dc1-charging/networkmanager"
reject dc1-charging/networkmanager
rm "$root/etc/runlevels/dc1-charging/networkmanager"
for svc in init.d/dc1-charging-monitor init.d/dc1-boot-mode init.d/dc1-launch-boost init.d/sshd user/init.d/dbus user/init.d/pipewire-pulse; do
	mv "$root/etc/$svc" "$tmp/service"
	reject "/etc/$svc"
	mv "$tmp/service" "$root/etc/$svc"
done
chmod 644 "$root/etc/init.d/networkmanager"
reject /etc/init.d/networkmanager
chmod 755 "$root/etc/init.d/networkmanager"
ln -sfn /bin/sh "$root/etc/init.d/sddm"
reject /etc/init.d/sddm
ln -sfn display-manager "$root/etc/init.d/sddm"
for svc in sshd crond networkmanager local; do
	ln -s "/etc/init.d/$svc" "$root/etc/runlevels/boot/$svc"
	reject "boot/$svc"
	rm "$root/etc/runlevels/boot/$svc"
done
duplicate=$root/home/dc1/.config/rc/runlevels/default/dbus
ln -s /etc/user/init.d/dbus "$duplicate"
reject default/dbus
rm "$duplicate"
chmod 0700 "$root/etc/tcb"
reject /etc/tcb
chmod 0711 "$root/etc/tcb"
for db in passwd shadow; do
	mv "$root/etc/$db" "$tmp/db"
	: > "$root/etc/$db"
	reject "/etc/$db"
	mv "$tmp/db" "$root/etc/$db"
done
cp "$conf" "$conf.apk-new"
reject 10-dc1.conf.apk-new
rm "$conf.apk-new"
sed -i 's/^User=dc1$/User=other/' "$conf"
reject 10-dc1.conf

echo "rootfs service tests passed"
