#!/bin/sh
# Offline Vanilla Alpine packaging and helper verification.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
aports_dir=$(CDPATH= cd -- "$script_dir/../aports" && pwd)
kernel_dir="$aports_dir/linux-dc1"
eudev_dir="$aports_dir/eudev"
base_dir="$aports_dir/dc1-base"
audio_dir="$aports_dir/dc1-audio"
desktop_dir="$aports_dir/dc1-desktop"
plasma_nm_dir="$aports_dir/plasma-nm"
plasma_keyboard_dir="$aports_dir/plasma-keyboard"
plasma_mobile_dir="$aports_dir/plasma-mobile"

fail() {
	echo "Vanilla Alpine packaging verification failed: $*" >&2
	exit 1
}

for file in \
	"$script_dir/versions.env" \
	"$kernel_dir/APKBUILD" \
	"$kernel_dir/required.config" \
	"$eudev_dir/APKBUILD" \
	"$base_dir/APKBUILD" \
	"$audio_dir/APKBUILD" \
	"$desktop_dir/APKBUILD" \
	"$plasma_nm_dir/APKBUILD" \
	"$plasma_keyboard_dir/APKBUILD" \
	"$plasma_mobile_dir/APKBUILD"; do
	[ -f "$file" ] || fail "missing $file"
done

for s in \
	"$script_dir/build-packages.sh" \
	"$script_dir/build-rootfs.sh" \
	"$script_dir/setup-rootfs-services.sh" \
	"$script_dir/export-artifacts.sh" \
	"$script_dir/check-release-version-identity.sh" \
	"$script_dir/sign-apkindex.sh" \
	"$script_dir/make-ext4-image.sh" \
	"$script_dir/prefetch-kernel-distfile.sh" \
	"$script_dir/dc1-migrate.sh" \
	"$script_dir/verify.sh" \
	"$script_dir/../boot/repack-boot.sh" \
	"$script_dir/../boot/dtbswap/prepare-dtb.sh" \
	"$script_dir/../boot/dtbswap/pack.sh" \
	"$script_dir/tests/test_repack_boot.sh" \
	"$script_dir/tests/test_sign_apkindex.sh" \
	"$kernel_dir/APKBUILD" \
	"$eudev_dir/APKBUILD" \
	"$base_dir/APKBUILD" \
	"$audio_dir/APKBUILD" \
	"$desktop_dir/APKBUILD" \
	"$plasma_nm_dir/APKBUILD" \
	"$plasma_keyboard_dir/APKBUILD" \
	"$plasma_mobile_dir/APKBUILD"; do
	sh -n "$s"
done

python3 -c 'compile(open(__import__("sys").argv[1], encoding="utf-8").read(), __import__("sys").argv[1], "exec")' \
	"$script_dir/make-rootfs-archive.py"
python3 "$script_dir/tests/test_make_rootfs_archive.py"
python3 -c 'compile(open(__import__("sys").argv[1], encoding="utf-8").read(), __import__("sys").argv[1], "exec")' \
	"$script_dir/apk_version_compare.py"
python3 -c 'compile(open(__import__("sys").argv[1], encoding="utf-8").read(), __import__("sys").argv[1], "exec")' \
	"$script_dir/check-qml-aot.py"
python3 "$script_dir/tests/test_apk_version_compare.py"
python3 "$script_dir/tests/test_bootstrap_alpine_apk.py"
python3 "$script_dir/tests/test_verify_kernel_artifacts.py"
python3 "$script_dir/tests/test_verify_kernel_modules.py"
python3 "$script_dir/tests/test_kernel_config.py"
python3 "$script_dir/tests/test_kernel_local_install.py"

# Positional source/sha512sums verification across all eight Alpine recipes.
for dir in "$kernel_dir" "$eudev_dir" "$base_dir" "$audio_dir" "$desktop_dir" \
	"$plasma_nm_dir" "$plasma_keyboard_dir" "$plasma_mobile_dir"; do
	(
		cd "$dir" || exit 1
		startdir=$(pwd)
		srcdir="$startdir/src"
		# shellcheck disable=SC1090,SC1091
		. ./APKBUILD
		set -- $sha512sums
		[ $# -eq $(( $(set -- $source; echo $#) * 2 )) ] ||
			fail "$dir: source/checksum count mismatch"
		for src in $source; do
			hash=$1; file=$2; shift 2
			name=${src%%::*}
			name=${name##*/}
			[ "$name" = "$file" ] ||
				fail "$dir: '$name' is not paired with its own checksum '$file' (lists out of order?)"
			case "$src" in
				*::http://*|*::https://*|*::ftp://*|http://*|https://*|ftp://*)
					: remote source ;;
				*)
					echo "$hash  $name" | sha512sum -c >/dev/null 2>&1 ||
						fail "$dir: $name checksum mismatch" ;;
			esac
		done
	)
done

. "$script_dir/versions.env"
[ "${ALPINE_BRANCH:-}" = "edge" ] || fail "unexpected ALPINE_BRANCH"
[ ${#KERNEL_COMMIT} -eq 40 ] || fail "invalid KERNEL_COMMIT"
grep -qx 'CONFIG_HIGH_RES_TIMERS=y' "$kernel_dir/required.config" ||
	fail "high-resolution timers are required for GPU wake and desktop latency"
grep -qx 'CONFIG_MN29005=m' "$kernel_dir/required.config" ||
	fail "MN29005 ALS driver must remain modular"
grep -qx 'CONFIG_ANDROID_BINDER_IPC_RUST=y' "$kernel_dir/required.config" ||
	fail "built-in Rust Binder must remain enabled for Waydroid on Linux 7.4+"

# Firmware must come from upstream Alpine packages, never committed blobs.
grep -q 'linux-firmware-mediatek' "$base_dir/APKBUILD" ||
	fail "dc1-base no longer pulls upstream MediaTek firmware"
grep -q 'wireless-regdb' "$base_dir/APKBUILD" ||
	fail "dc1-base no longer pulls wireless-regdb"
find "$aports_dir" -name '*.bin' -print -quit | grep -q . &&
	fail "a firmware blob is committed in aports/" || :

# Ensure zero postmarketOS / pmbootstrap dependencies leak back into recipes.
for bad in postmarketos-base devicepkg-dev pmb:cross-native pmb:kconfigcheck; do
	! grep -R "$bad" "$aports_dir" >/dev/null ||
		fail "legacy postmarketOS dependency found in aports/: $bad"
done

grep -qF 'bluez5.hfphsp-backend-native-modem = "none"' \
	"$audio_dir/55-dc1-audio.conf" || fail "WirePlumber still probes ModemManager"

grep -q "_commit=\"$KERNEL_COMMIT\"" "$kernel_dir/APKBUILD" ||
	fail "kernel commit drift"
grep -q 'github.com/denysvitali/$_repository/archive/$_commit.tar.gz' \
	"$kernel_dir/APKBUILD" || fail "kernel source is not the pinned GitHub archive"
grep -q 'LLVM=/usr/lib/llvm20/bin/' "$kernel_dir/APKBUILD" || fail "compiler boundary drift"
grep -q 'LD=/usr/bin/ld.lld' "$kernel_dir/APKBUILD" || fail "compiler boundary drift"
grep -qx "pkgver=$KERNEL_VERSION" "$kernel_dir/APKBUILD" ||
	fail "KERNEL_VERSION in versions.env does not match linux-dc1 APKBUILD pkgver"

# Pin size and SHA-256 of boot/boot-signature.bin.
sig="$script_dir/../boot/boot-signature.bin"
[ "$(stat -c%s "$sig")" = "4096" ] || fail "boot-signature.bin is not 4096 bytes"
[ "$(sha256sum "$sig" | awk '{ print $1 }')" = \
	"403d35c3dfd74f04d0c3e20b17f4031b3cbedb7de656b44ceb70b90580dd8009" ] ||
	fail "boot-signature.bin hash drifted from the recorded provenance"

# Kernel build ccache and DTB invariants.
grep -qF 'CC="ccache clang-20"' "$kernel_dir/APKBUILD" ||
	fail "kernel build no longer routes the compiler through ccache"
grep -qF 'HOSTCC="clang-20"' "$kernel_dir/APKBUILD" ||
	fail "kernel build does not pass single-token HOSTCC=clang-20 (required by rustc -Clinker)"
grep -qF 'HOSTLD=/usr/bin/ld.lld' "$kernel_dir/APKBUILD" ||
	fail "kernel host linker boundary drift"
grep -qF 'HOSTCC="gcc"' "$kernel_dir/APKBUILD" ||
	fail "DTB host compiler workaround drift"
grep -qF 'ccache saw zero compiles' "$kernel_dir/APKBUILD" ||
	fail "kernel build lost its ccache positive control"
grep -qF 'ccache' "$kernel_dir/APKBUILD" || fail "ccache is not a makedepend"

# Builders must never invoke deployment primitives.
for forbidden in flasher fastboot ssh scp /dev/sd; do
	! grep -E "(^|[^A-Za-z0-9_-])$forbidden([^A-Za-z0-9_-]|$)" \
		"$script_dir/build-packages.sh" "$script_dir/build-rootfs.sh" \
		"$script_dir/setup-rootfs-services.sh" \
		"$script_dir/export-artifacts.sh" "$script_dir/make-ext4-image.sh" >/dev/null ||
		fail "builder contains forbidden deployment primitive: $forbidden"
done

grep -qF 'label=${3:-jagar-root}' "$script_dir/make-ext4-image.sh" ||
	fail "ext4 default label drift"
grep -qF 'export-artifacts.sh' "$script_dir/build-rootfs.sh" ||
	fail "rootfs build no longer exports artifacts"
grep -qF 'jagar-rootfs.ext4" jagar-root' "$script_dir/export-artifacts.sh" ||
	fail "rootfs image is not built with the jagar-root label"
grep -qF 'touch -h -d "@$SOURCE_DATE_EPOCH"' "$script_dir/../installer/build.sh" ||
	fail "initramfs staging mtimes are not normalized"
grep -qF -- '--renumber-inodes' "$script_dir/../installer/build.sh" ||
	fail "initramfs cpio inode allocation is not reproducible"

grep -q 'RUN+="/usr/libexec/dc1-gpu-freq apply"' "$base_dir/90-dc1.rules" ||
	fail "udev no longer applies GPU limits through dc1-gpu-freq"
grep -E 'ATTR\{min_freq\}' "$base_dir/90-dc1.rules" &&
	fail "udev hardcodes GPU min_freq again" || :

grep -qF 'setup-rootfs-services.sh' "$script_dir/build-rootfs.sh" ||
	fail "rootfs no longer configures and checks OpenRC services"
sh "$script_dir/tests/test_package_cache.sh"
sh "$script_dir/tests/test_rootfs_services.sh"
grep -qF '/etc/periodic/hourly/$job' "$base_dir/APKBUILD" ||
	fail "dc1-base no longer installs the hourly dc1-periodic entries"

for helper in \
	"$base_dir/dc1-gpu-freq" \
	"$base_dir/dc1-battery-state" \
	"$base_dir/dc1-battery-state.initd" \
	"$base_dir/dc1-bluetooth" \
	"$base_dir/dc1-boot-sync" \
	"$base_dir/dc1-boot-order.conf" \
	"$base_dir/dc1-display-gate" \
	"$base_dir/dc1-frontlight" \
	"$base_dir/dc1-gpu" \
	"$base_dir/dc1-owner-settings" \
	"$base_dir/dc1-update" \
	"$base_dir/dc1-periodic" \
	"$base_dir/dc1-fstrim" \
	"$base_dir/dc1-migrate" \
	"$base_dir/dc1-warmth" \
	"$base_dir/dc1-usb-gadget" \
	"$base_dir/dc1-usb-host" \
	"$base_dir/dc1-boot-mode" \
	"$base_dir/dc1-boot-mode.initd" \
	"$base_dir/dc1-charging-monitor" \
	"$base_dir/dc1-charging-monitor.initd" \
	"$base_dir/dc1-poweroff" \
	"$base_dir/dc1-rtcsync.initd" \
	"$base_dir/dc1-base.trigger" \
	"$base_dir/dc1-base.post-install" \
	"$base_dir/dc1-base.post-upgrade" \
	"$audio_dir/dc1-audio" \
	"$audio_dir/dc1-audio.post-install" \
	"$desktop_dir/dc1-first-boot" \
	"$desktop_dir/dc1-desktop.post-install" \
	"$desktop_dir/dc1-desktop.post-upgrade" \
	"$desktop_dir/dc1-session-bus-migrate" \
	"$desktop_dir/sddm.confd-default" \
	"$desktop_dir/dc1-kwin-wayland-only" \
	"$desktop_dir/dc1-plasmashell-boost" \
	"$desktop_dir/dc1-wayland-only.sh" \
	"$desktop_dir/dc1-vellum.sh" \
	"$desktop_dir/dc1-kwin-gpu.sh" \
	"$desktop_dir/dc1-powerdevil.sh" \
	"$desktop_dir/dc1-autostart.sh"; do
	sh -n "$helper"
done

for pyhelper in \
	"$desktop_dir/dc1-gpu-settings" \
	"$desktop_dir/dc1-charging-settings" \
	"$desktop_dir/dc1-frontlight-settings"; do
	python3 -c 'compile(open(__import__("sys").argv[1], encoding="utf-8").read(), __import__("sys").argv[1], "exec")' \
		"$pyhelper"
done

python3 "$script_dir/tests/test_gpu_settings_poll.py"
python3 "$script_dir/tests/test_app_launch.py"
sh "$script_dir/tests/test_device_trigger.sh"
sh "$script_dir/tests/test_kwin_gpu.sh"
sh "$script_dir/tests/test_repack_boot.sh"
sh "$script_dir/tests/test_make_ext4_image.sh"
sh "$script_dir/tests/test_export_artifacts.sh"
sh "$script_dir/tests/test_prefetch_kernel_distfile.sh"
sh "$script_dir/tests/test_release_version_identity.sh"
python3 "$script_dir/tests/test_publish_release.py"
sh "$script_dir/tests/test_sign_apkindex.sh"

echo "Vanilla Alpine packaging verification passed"
