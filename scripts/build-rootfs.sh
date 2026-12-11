#!/bin/sh
# Build the Daylight DC-1 Vanilla Alpine rootfs and export release artifacts.
# Uses standard Alpine apk.static + abuild (zero postmarketOS / pmbootstrap).
# Never writes to block devices or deploys directly to hardware.
set -eu

usage() {
	echo "usage: $0 [--validate-only] [--skip-build] WORK_DIRECTORY OUTPUT_DIRECTORY" >&2
	exit 2
}

validate_only=no
skip_build=no
while [ "$#" -gt 0 ]; do
	case "$1" in
		--validate-only) validate_only=yes; shift ;;
		--skip-build) skip_build=yes; shift ;;
		*) break ;;
	esac
done
[ "$#" -eq 2 ] || usage
case "$1:$2" in
	*:/|*:/dev|*:/dev/*|/:*|/dev:*|/dev/*:*) echo "refusing unsafe path" >&2; exit 2 ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
aports_dir="$repo_dir/aports"
. "$script_dir/versions.env"

work_dir=$(mkdir -p -- "$1" && CDPATH= cd -- "$1" && pwd)
output_dir=$(mkdir -p -- "$2" && CDPATH= cd -- "$2" && pwd)
[ -z "$(find "$output_dir" -mindepth 1 -maxdepth 1 -print -quit)" ] || {
	echo "output directory must be empty: $output_dir" >&2
	exit 1
}

for forbidden in wifi.conf wifi.txt authorized_keys id_rsa id_ed25519; do
	if find "$script_dir" "$aports_dir" -name "$forbidden" -print -quit | grep -q .; then
		echo "refusing credential-like packaging input: $forbidden" >&2
		exit 1
	fi
done

for pkg in linux-dc1 eudev dc1-base dc1-audio plasma-nm plasma-keyboard plasma-mobile dc1-desktop; do
	[ -f "$aports_dir/$pkg/APKBUILD" ] || {
		echo "missing recipe: $aports_dir/$pkg/APKBUILD" >&2
		exit 1
	}
	sh -n "$aports_dir/$pkg/APKBUILD"
done

if [ "$validate_only" = yes ]; then
	echo "validated Vanilla Alpine package recipes"
	exit 0
fi

for tool in python3 curl tar zstd sha256sum sha512sum od find awk; do
	command -v "$tool" >/dev/null || {
		echo "missing required tool: $tool" >&2
		exit 1
	}
done

as_root() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	elif command -v sudo >/dev/null; then
		sudo env DC1_SOURCE_VERSION="${DC1_SOURCE_VERSION:-}" "$@"
	else
		echo "root privilege (or sudo) required for Alpine chroot assembly" >&2
		exit 1
	fi
}

# Phase timings for the CI annotation; not a release artifact.
DC1_TIMING_FILE="$work_dir/build-timings.txt"
export DC1_TIMING_FILE
: >"$DC1_TIMING_FILE"
timed() {
	label=$1
	shift
	t0=$(date +%s)
	"$@"
	echo "$label $(( $(date +%s) - t0 ))s" >>"$DC1_TIMING_FILE"
}

if [ "$skip_build" = no ]; then
	timed packages as_root sh "$script_dir/build-packages.sh" "$work_dir"
fi

bootstrap_dir="$work_dir/apk-bootstrap"
apk_static="$bootstrap_dir/apk.static"
if [ ! -x "$apk_static" ]; then
	rm -rf "$bootstrap_dir"
	mkdir -p "$bootstrap_dir"
	python3 "$script_dir/bootstrap-alpine-apk.py" "$bootstrap_dir" >/dev/null
fi

pkg_repo="$work_dir/packages/aports"
abuild_dir="$work_dir/config_abuild"
apk_cache="$work_dir/cache_apk_aarch64"
rootfs_dir="$work_dir/rootfs"

assemble_rootfs() {
	rm -rf "$rootfs_dir"
	mkdir -p "$rootfs_dir/etc/apk/keys" "$rootfs_dir/etc/apk" "$rootfs_dir/var/cache/apk"
	cp -a "$script_dir/alpine-keys/"*.pub "$rootfs_dir/etc/apk/keys/"
	cp -f "$abuild_dir"/*.rsa.pub "$rootfs_dir/etc/apk/keys/"

	cat > "$rootfs_dir/etc/apk/repositories" <<EOF
https://dl-cdn.alpinelinux.org/alpine/edge/main
https://dl-cdn.alpinelinux.org/alpine/edge/community
$pkg_repo
EOF

	"$apk_static" --root "$rootfs_dir" --initdb --arch aarch64 \
		--cache-dir "$apk_cache" \
		add \
		alpine-base \
		openrc \
		tzdata \
		chrony \
		chrony-openrc \
		sudo \
		linux-dc1 \
		eudev \
		dc1-base \
		dc1-audio \
		plasma-nm \
		plasma-keyboard \
		plasma-mobile \
		dc1-desktop

	# Warn-only: report Alpine packages whose embedded QML AOT bytecode does
	# not match the installed QtQml (each such unit is compiled from source at
	# every start). The fix is an Alpine rebuild, so this never fails a build.
	python3 "$script_dir/check-qml-aot.py" "$rootfs_dir" ||
		echo "WARNING: check-qml-aot.py could not scan $rootfs_dir" >&2

	# Replace build-time local repo line with pure official Alpine edge repos;
	# /etc/apk/repositories.d/dc1.list (from dc1-base) serves the signed DC-1 repo.
	cat > "$rootfs_dir/etc/apk/repositories" <<'EOF'
https://dl-cdn.alpinelinux.org/alpine/edge/main
https://dl-cdn.alpinelinux.org/alpine/edge/community
EOF
	# Remove transient CI abuild signing key; keep Alpine keys + dc1-apk.rsa.pub.
	for pub in "$abuild_dir"/*.rsa.pub; do
		[ -f "$pub" ] || continue
		rm -f "$rootfs_dir/etc/apk/keys/$(basename "$pub")"
	done

	# Basic system identity and mounts.
	echo "dc1" > "$rootfs_dir/etc/hostname"
	cat > "$rootfs_dir/etc/hosts" <<'EOF'
127.0.0.1	localhost
::1		localhost
127.0.1.1	dc1
EOF
	cat > "$rootfs_dir/etc/fstab" <<'EOF'
LABEL=jagar-root	/	ext4	defaults,noatime	0	1
EOF

	# Create build-time placeholder account (renamed & password-hashed by
	# installer/src/provision.sh before sshd is enabled). Lock root.
	chroot "$rootfs_dir" /usr/bin/env -i \
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		SHELL=/bin/sh \
		/bin/sh -eu <<'EOF'
passwd -l root >/dev/null 2>&1 || true
if ! id dc1 >/dev/null 2>&1; then
	adduser -D -u 1000 -s /bin/sh dc1
fi
for grp in wheel audio video input netdev plugdev seat; do
	addgroup "$grp" 2>/dev/null || true
	addgroup dc1 "$grp" 2>/dev/null || true
done
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
chmod 0440 /etc/sudoers.d/wheel
EOF

	# Enable OpenRC services cleanly across runlevels.
	# sshd stays disabled here and is enabled by provision.sh once a real
	# password hash replaces the build placeholder.
	mkdir -p \
		"$rootfs_dir/etc/runlevels/sysinit" \
		"$rootfs_dir/etc/runlevels/boot" \
		"$rootfs_dir/etc/runlevels/default" \
		"$rootfs_dir/etc/runlevels/shutdown"

	# No hwdrivers: it is mdev's coldplug. udev-trigger replays an add event
	# for every device and 80-drivers.rules loads each MODALIAS, so its two
	# extra find+modprobe passes (~0.4 s) loaded nothing new.
	for svc in devfs dmesg udev udev-trigger udev-settle cgroups; do
		[ -f "$rootfs_dir/etc/init.d/$svc" ] &&
			ln -sf "/etc/init.d/$svc" "$rootfs_dir/etc/runlevels/sysinit/$svc"
	done
	for svc in root localmount loopback modules sysctl hostname bootmisc seedrng syslog \
		dc1-display-gate dc1-gpu dc1-usb-gadget; do
		[ -f "$rootfs_dir/etc/init.d/$svc" ] &&
			ln -sf "/etc/init.d/$svc" "$rootfs_dir/etc/runlevels/boot/$svc"
	done
	# polkit is not listed: polkitd is D-Bus activated. elogind activates it
	# when the autologin session opens, before OpenRC would reach polkit, and
	# a second, supervised polkitd then loses the bus name and is marked failed.
	# crond runs /etc/periodic: dc1-base's weekly dc1-update and dc1-fstrim.
	# Default runlevel only, so no other softlevel starts maintenance; the
	# marker tells dc1-base.post-upgrade the image already enabled it, so an
	# owner's later `rc-update del crond default` sticks.
	for svc in udev-postmount dbus elogind networkmanager bluetooth iio-sensor-proxy \
		chronyd crond dc1-audio dc1-bluetooth dc1-frontlight dc1-screen-backlight \
		dc1-rtcsync dc1-battery-state dc1-boot-sync dc1-first-boot sddm; do
		[ -f "$rootfs_dir/etc/init.d/$svc" ] &&
			ln -sf "/etc/init.d/$svc" "$rootfs_dir/etc/runlevels/default/$svc"
	done
	[ -L "$rootfs_dir/etc/runlevels/default/crond" ] || {
		echo "ERROR: rootfs has no crond; dc1-update would never run" >&2
		exit 1
	}
	mkdir -p "$rootfs_dir/var/lib/dc1"
	: >"$rootfs_dir/var/lib/dc1/crond-enabled"
	for svc in mount-ro killprocs savecache; do
		[ -f "$rootfs_dir/etc/init.d/$svc" ] &&
			ln -sf "/etc/init.d/$svc" "$rootfs_dir/etc/runlevels/shutdown/$svc"
	done
	rm -f "$rootfs_dir/etc/runlevels/default/sshd"

	# Enable OpenRC user services, started on login via openrc-user-pam
	# (pam_openrc.so in base-session). The session D-Bus goes in the user
	# "boot" runlevel: openrc-user exports only that runlevel's environment
	# (DBUS_SESSION_BUS_ADDRESS) into PAM before login continues, so SDDM's
	# Plasma session joins this bus instead of plasma-dbus-run-session-if-needed
	# starting a second one, and PipeWire and Plasma share a bus.
	# xdg-desktop-portal is not a user service: it would start before the
	# session with no XDG_CURRENT_DESKTOP or WAYLAND_DISPLAY and pick the
	# wrong backends; D-Bus activation starts it with Plasma's environment.
	mkdir -p \
		"$rootfs_dir/etc/skel/.config/rc/runlevels/boot" \
		"$rootfs_dir/etc/skel/.config/rc/runlevels/default" \
		"$rootfs_dir/home/dc1/.config/rc/runlevels/boot" \
		"$rootfs_dir/home/dc1/.config/rc/runlevels/default"
	for usvc in dbus:boot pipewire:default pipewire-pulse:default wireplumber:default; do
		ulevel=${usvc#*:}
		usvc=${usvc%%:*}
		if [ -f "$rootfs_dir/etc/user/init.d/$usvc" ]; then
			ln -sf "/etc/user/init.d/$usvc" \
				"$rootfs_dir/etc/skel/.config/rc/runlevels/$ulevel/$usvc"
			ln -sf "/etc/user/init.d/$usvc" \
				"$rootfs_dir/home/dc1/.config/rc/runlevels/$ulevel/$usvc"
		fi
	done
	chown -R 1000:1000 "$rootfs_dir/home/dc1/.config"

	# Never ship a resolver file from the build host or a package script.
	# NetworkManager writes /etc/resolv.conf on the first connection; a
	# leftover one (for example a systemd-resolved stub pointing at
	# 127.0.0.53) leaves the device without DNS, and so without NTP.
	rm -f "$rootfs_dir/etc/resolv.conf"

	# Strip chroot apk cache from rootfs image.
	rm -rf "$rootfs_dir/var/cache/apk/"*
}

if [ "$(id -u)" -eq 0 ]; then
	timed rootfs-assemble assemble_rootfs
else
	# Re-invoke self as root for chroot assembly? Keep assembly in a sub-script
	# or run directly when invoked via sudo in CI.
	echo "build-rootfs.sh requires root (run via sudo)" >&2
	exit 1
fi

printf 'alpine=edge\nkernel=%s\nkernel_version=%s\n' \
	"$KERNEL_COMMIT" "$KERNEL_VERSION" > "$work_dir/SOURCES"

timed export sh "$script_dir/export-artifacts.sh" \
	"$rootfs_dir" "$work_dir/packages" "$work_dir/SOURCES" "$output_dir"

echo "wrote Vanilla Alpine rootfs, packages, and manifests to $output_dir"
