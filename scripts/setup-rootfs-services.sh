#!/bin/sh
# Set up the freshly assembled image only. Package hooks may have skipped
# services in the build chroot, so require the first-login paths before export.
set -eu

fail() { echo "rootfs services: $*" >&2; exit 1; }

[ "$#" -eq 1 ] && [ -d "$1" ] || fail "expected a staging directory"
CDPATH= cd -P -- "$1"
[ "$PWD" != / ] || fail "refusing the live root"
[ -d home/dc1 ] && [ ! -L home/dc1 ] || fail "missing /home/dc1"
# Provisioning renames this account and the builder assigns its user
# services to 1000:1000. Catch mismatched packages before shipping the image.
awk -F: '
	$1 == "dc1" { count++; valid = ($3 == 1000 && $4 == 1000 && $6 == "/home/dc1") }
	END { exit !(count == 1 && valid) }
' etc/passwd || fail "expected dc1 (1000:1000) in /etc/passwd"
awk -F: '$1 == "dc1" { count++ } END { exit count != 1 }' etc/shadow ||
	fail "expected one dc1 entry in /etc/shadow"

# An absolute link in the image must resolve against the staged tree, even
# on an Alpine build host with the same services installed.
require_service() {
	path=$1
	depth=0
	while [ -L ".$path" ]; do
		depth=$((depth + 1))
		[ "$depth" -le 40 ] || fail "symlink loop at $1"
		target=$(readlink ".$path")
		case "$target" in
			/*) path=$target ;;
			*) path=${path%/*}/$target ;;
		esac
	done
	[ -f ".$path" ] && [ -x ".$path" ] || fail "missing or non-executable $1"
}

enable_service() {
	require_service "$1"
	mkdir -p "$2"
	ln -sfn "$1" "$2/${1##*/}"
	[ "$(readlink "$2/${1##*/}")" = "$1" ] || fail "cannot enable $1 in $2"
}

# Keep the optional Alpine boot helpers when the installed packages ship them.
# udev-trigger already handles coldplug, so leave mdev's hwdrivers disabled.
for level in sysinit boot default shutdown; do
	mkdir -p "etc/runlevels/$level"
	case "$level" in
		sysinit) optional="devfs dmesg udev-settle cgroups" ;;
		boot) optional="root loopback modules sysctl hostname bootmisc seedrng syslog" ;;
		default) optional="udev-postmount bluetooth iio-sensor-proxy chronyd" ;;
		shutdown) optional="mount-ro killprocs savecache" ;;
	esac
	for svc in $optional; do
		[ -f "etc/init.d/$svc" ] || continue
		ln -sf "/etc/init.d/$svc" "etc/runlevels/$level/$svc"
	done
done

for svc in udev udev-trigger; do
	enable_service "/etc/init.d/$svc" etc/runlevels/sysinit
done
for svc in localmount dc1-boot-mode dc1-display-gate dc1-gpu dc1-usb-gadget; do
	enable_service "/etc/init.d/$svc" etc/runlevels/boot
done
# polkitd is D-Bus activated. A second, supervised instance loses the bus name.
for svc in dbus elogind networkmanager crond dc1-audio dc1-bluetooth dc1-frontlight \
	dc1-screen-backlight dc1-rtcsync dc1-battery-state dc1-boot-sync \
	dc1-launch-boost dc1-first-boot sddm; do
	enable_service "/etc/init.d/$svc" etc/runlevels/default
done

# Charging inherits sysinit and boot. Its own runlevel must be limited to
# the monitor, the battery anchor and the clock service.
for svc in dc1-charging-monitor dc1-rtcsync dc1-battery-state; do
	require_service "/etc/init.d/$svc"
	[ "$(readlink "etc/runlevels/dc1-charging/$svc")" = "/etc/init.d/$svc" ] ||
		fail "missing charging service $svc"
done
for entry in etc/runlevels/dc1-charging/*; do
	case ${entry##*/} in
		dc1-charging-monitor|dc1-rtcsync|dc1-battery-state) ;;
		*) fail "unexpected charging service $entry" ;;
	esac
done
for path in /usr/libexec/dc1-boot-mode /usr/libexec/dc1-poweroff /usr/libexec/dc1-charging-monitor \
	/usr/libexec/elogind/system-shutdown/dc1-boot-mode /usr/libexec/dc1-charging-display /usr/sbin/dc1-pwrkey; do
	require_service "$path"
done

# Only provision.sh may enable sshd, after setting the owner's password.
require_service /etc/init.d/sshd
rm -f etc/runlevels/default/sshd
for entry in etc/runlevels/*/sshd etc/runlevels/*/crond etc/runlevels/sysinit/hwdrivers; do
	[ "$entry" != etc/runlevels/default/crond ] || continue
	[ ! -e "$entry" ] && [ ! -L "$entry" ] || fail "unexpected service $entry"
done
# Any new service inherited by charging needs review in dc1-boot-mode.
for entry in etc/runlevels/boot/* etc/runlevels/sysinit/*; do
	case ${entry#etc/runlevels/} in
		sysinit/cgroups|sysinit/devfs|sysinit/dmesg|sysinit/udev|sysinit/udev-trigger|sysinit/udev-settle|\
		boot/root|boot/loopback|boot/modules|boot/sysctl|boot/hostname|boot/bootmisc|boot/seedrng|boot/syslog|\
		boot/localmount|boot/dc1-boot-mode|boot/dc1-display-gate|boot/dc1-gpu|boot/dc1-usb-gadget) ;;
		*) fail "unexpected shared service $entry" ;;
	esac
	[ "$(readlink "$entry")" = "/etc/init.d/${entry##*/}" ] || fail "unexpected target for $entry"
done
# Preserve a later owner decision to disable crond across dc1-base upgrades.
mkdir -p var/lib/dc1
: >var/lib/dc1/crond-enabled

# openrc-user exports the boot runlevel's DBUS_SESSION_BUS_ADDRESS into PAM.
# Plasma and PipeWire need that same bus. Let D-Bus activate the desktop
# portal after the session has set XDG_CURRENT_DESKTOP and WAYLAND_DISPLAY.
for home in etc/skel home/dc1; do
	levels=$home/.config/rc/runlevels
	enable_service /etc/user/init.d/dbus "$levels/boot"
	for svc in pipewire pipewire-pulse wireplumber; do
		enable_service "/etc/user/init.d/$svc" "$levels/default"
	done
	for entry in "$levels/default/dbus" "$levels/default/xdg-desktop-portal"; do
		[ ! -e "$entry" ] && [ ! -L "$entry" ] || fail "unexpected user service $entry"
	done
done

# SDDM reads all files in its drop-in directory. A stray .apk-new can undo
# the installer's later account rename. Screen lockers need traversable tcb.
conf=etc/sddm.conf.d/10-dc1.conf
[ ! -e "$conf.apk-new" ] || fail "unexpected $conf.apk-new"
awk '
	/^\[/ { section = $0 }
	section == "[General]" && /^DisplayServer=/ { wayland = ($0 == "DisplayServer=wayland") }
	section == "[Autologin]" && /^User=/ { user = ($0 == "User=dc1") }
	section == "[Autologin]" && /^Session=/ { session = ($0 == "Session=plasma-mobile") }
	END { exit !(wayland && user && session) }
' "$conf" || fail "expected Wayland and dc1 Plasma Mobile autologin in $conf"
[ -d etc/tcb ] && [ "$(stat -c %a etc/tcb)" = 711 ] || fail "expected /etc/tcb mode 0711"
