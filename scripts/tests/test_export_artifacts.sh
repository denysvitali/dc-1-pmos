#!/bin/sh
# Exercise export-artifacts.sh against a synthetic Vanilla Alpine rootfs.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exporter="$here/../export-artifacts.sh"
aports="$here/../../aports"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "export-artifacts test failed: $*" >&2; exit 1; }

apkbuild_field() {
	awk -F= -v f="$2" '$1 == f { gsub(/"/, "", $2); print $2; exit }' "$1"
}

kernel_ver=$(apkbuild_field "$aports/linux-dc1/APKBUILD" pkgver)
kernel_rel=$(apkbuild_field "$aports/linux-dc1/APKBUILD" pkgrel)
base_ver=$(apkbuild_field "$aports/dc1-base/APKBUILD" pkgver)
base_rel=$(apkbuild_field "$aports/dc1-base/APKBUILD" pkgrel)
audio_ver=$(apkbuild_field "$aports/dc1-audio/APKBUILD" pkgver)
audio_rel=$(apkbuild_field "$aports/dc1-audio/APKBUILD" pkgrel)
desktop_ver=$(apkbuild_field "$aports/dc1-desktop/APKBUILD" pkgver)
desktop_rel=$(apkbuild_field "$aports/dc1-desktop/APKBUILD" pkgrel)
nm_ver=$(apkbuild_field "$aports/plasma-nm/APKBUILD" pkgver)
nm_rel=$(apkbuild_field "$aports/plasma-nm/APKBUILD" pkgrel)
kb_ver=$(apkbuild_field "$aports/plasma-keyboard/APKBUILD" pkgver)
kb_rel=$(apkbuild_field "$aports/plasma-keyboard/APKBUILD" pkgrel)
pm_ver=$(apkbuild_field "$aports/plasma-mobile/APKBUILD" pkgver)
pm_rel=$(apkbuild_field "$aports/plasma-mobile/APKBUILD" pkgrel)
eudev_ver=$(apkbuild_field "$aports/eudev/APKBUILD" pkgver)
eudev_rel=$(apkbuild_field "$aports/eudev/APKBUILD" pkgrel)
eudev_rootfs="eudev eudev-libs eudev-openrc eudev-hwids"

root="$tmp/rootfs"
mkdir -p "$root/sbin" "$root/etc" "$root/boot/dtbs/mediatek" \
	"$root/usr/share/kernel/dc1"
printf '#!/bin/sh\n' >"$root/sbin/init"
chmod 0755 "$root/sbin/init"
printf 'ID=alpine\n' >"$root/etc/os-release"
printf 'synthetic kernel\n' | gzip -n >"$root/boot/vmlinuz"
printf '\320\015\376\355synthetic device tree\n' \
	>"$root/boot/dtbs/mediatek/mt8781-daylight-jagar.dtb"
printf '7.4.0-rc6-dc1\n' >"$root/usr/share/kernel/dc1/kernel.release"

write_installed_db() {
	r=$1; kv=$2; mv=$3; bv=$4; av=$5; dv=$6; extra=${7:-}
	mkdir -p "$r/lib/apk/db"
	: >"$r/lib/apk/db/installed"
	[ "$kv" = - ] || printf 'P:linux-dc1\nV:%s\nA:aarch64\n\n' "$kv" >>"$r/lib/apk/db/installed"
	[ "$mv" = - ] || printf 'P:linux-dc1-modules\nV:%s\nA:aarch64\n\n' "$mv" >>"$r/lib/apk/db/installed"
	[ "$bv" = - ] || printf 'P:dc1-base\nV:%s\nA:aarch64\n\n' "$bv" >>"$r/lib/apk/db/installed"
	[ "$av" = - ] || printf 'P:dc1-audio\nV:%s\nA:noarch\n\n' "$av" >>"$r/lib/apk/db/installed"
	[ "$dv" = - ] || printf 'P:dc1-desktop\nV:%s\nA:noarch\n\n' "$dv" >>"$r/lib/apk/db/installed"
	printf 'P:plasma-nm\nV:%s\nA:aarch64\n\n' "$nm_ver-r$nm_rel" >>"$r/lib/apk/db/installed"
	printf 'P:plasma-keyboard\nV:%s\nA:aarch64\n\n' "$kb_ver-r$kb_rel" >>"$r/lib/apk/db/installed"
	printf 'P:plasma-mobile\nV:%s\nA:aarch64\n\n' "$pm_ver-r$pm_rel" >>"$r/lib/apk/db/installed"
	for p in $eudev_rootfs; do
		printf 'P:%s\nV:%s\nA:aarch64\n\n' "$p" "$eudev_ver-r$eudev_rel" >>"$r/lib/apk/db/installed"
	done
	[ -z "$extra" ] || printf '%s\n\n' "$extra" >>"$r/lib/apk/db/installed"
}

write_installed_db "$root" \
	"$kernel_ver-r$kernel_rel" "$kernel_ver-r$kernel_rel" \
	"$base_ver-r$base_rel" "$audio_ver-r$audio_rel" "$desktop_ver-r$desktop_rel"

packages="$tmp/packages/aports/aarch64"
mkdir -p "$packages"
kernel_apk="linux-dc1-$kernel_ver-r$kernel_rel.apk"
modules_apk="linux-dc1-modules-$kernel_ver-r$kernel_rel.apk"
base_apk="dc1-base-$base_ver-r$base_rel.apk"
audio_apk="dc1-audio-$audio_ver-r$audio_rel.apk"
desktop_apk="dc1-desktop-$desktop_ver-r$desktop_rel.apk"
nm_apk="plasma-nm-$nm_ver-r$nm_rel.apk"
kb_apk="plasma-keyboard-$kb_ver-r$kb_rel.apk"
pm_apk="plasma-mobile-$pm_ver-r$pm_rel.apk"

mkdir -p "$tmp/kernel-apk/boot"
cp "$root/boot/vmlinuz" "$tmp/kernel-apk/boot/vmlinuz"
tar -czf "$packages/$kernel_apk" -C "$tmp/kernel-apk" boot/vmlinuz

module_path=lib/modules/7.4.0-rc6-dc1
mkdir -p "$tmp/modules-apk/$module_path/kernel/drivers/usb"
printf 'module bytes\n' >"$tmp/modules-apk/$module_path/kernel/drivers/usb/test.ko"
printf 'kernel/drivers/usb/test.ko:\n' >"$tmp/modules-apk/$module_path/modules.dep"
printf 'alias usb:* test\n' >"$tmp/modules-apk/$module_path/modules.alias"
printf 'kernel/drivers/usb/core/usbcore.ko\n' >"$tmp/modules-apk/$module_path/modules.builtin"
tar -czf "$packages/$modules_apk" -C "$tmp/modules-apk" lib
cp -a "$tmp/modules-apk/lib/modules" "$root/lib/"

printf 'fake\n' >"$packages/$base_apk"
printf 'fake\n' >"$packages/$audio_apk"
printf 'fake\n' >"$packages/$desktop_apk"
printf 'fake\n' >"$packages/$nm_apk"
printf 'fake\n' >"$packages/$kb_apk"
printf 'fake\n' >"$packages/$pm_apk"
for p in $eudev_rootfs eudev-dev; do
	printf 'fake\n' >"$packages/$p-$eudev_ver-r$eudev_rel.apk"
done
printf 'stale\n' >"$packages/linux-dc1-0.1-r0.apk"
printf 'alpine=edge\n' >"$tmp/SOURCES"

out="$tmp/out"
mkdir "$out"
PMOS_EXT4_SIZE_MIB=32 sh "$exporter" "$root" "$tmp/packages" "$tmp/SOURCES" \
	"$out" >"$tmp/log" 2>&1 || { cat "$tmp/log" >&2; fail "export refused a valid tree"; }

for f in jagar-rootfs.tar.gz jagar-rootfs.ext4.zst FILES.tsv PACKAGES.tsv SOURCES \
	PROVENANCE SHA256SUMS boot/Image.gz boot/mt8781-daylight-jagar.dtb \
	"packages/$kernel_apk" "packages/$modules_apk" "packages/$base_apk" \
	"packages/$audio_apk" "packages/$desktop_apk" "packages/$nm_apk" \
	"packages/$kb_apk" "packages/$pm_apk"; do
	[ -s "$out/$f" ] || fail "missing or empty output: $f"
done
for p in $eudev_rootfs eudev-dev; do
	[ -s "$out/packages/$p-$eudev_ver-r$eudev_rel.apk" ] || fail "missing $p APK"
done
[ "$(find "$out/packages" -name '*.apk' | wc -l | tr -d ' ')" = 13 ] ||
	fail "export did not publish exactly 13 APKs"
(cd "$out" && sha256sum -c SHA256SUMS >/dev/null) ||
	fail "SHA256SUMS verification failed"

for line in distro=alpine-edge init=openrc desktop=plasma-mobile \
	flash_method=none boot_image_included=false hardware_verified=false \
	ext4_label=jagar-root deployable=rootfs-image-only device=daylight-jagar \
	kernel_release=7.4.0-rc6-dc1; do
	grep -qx "$line" "$out/PROVENANCE" || fail "PROVENANCE lacks $line"
done

# Reject stale installed version and reject leaked postmarketos-* packages.
root_stale="$tmp/root-stale"
cp -a "$root" "$root_stale"
write_installed_db "$root_stale" \
	"0.1-r0" "$kernel_ver-r$kernel_rel" \
	"$base_ver-r$base_rel" "$audio_ver-r$audio_rel" "$desktop_ver-r$desktop_rel"
mkdir "$tmp/out-stale"
if PMOS_EXT4_SIZE_MIB=32 sh "$exporter" "$root_stale" "$tmp/packages" \
	"$tmp/SOURCES" "$tmp/out-stale" >/dev/null 2>&1; then
	fail "accepted mismatched installed kernel version"
fi

root_pmos="$tmp/root-pmos"
cp -a "$root" "$root_pmos"
write_installed_db "$root_pmos" \
	"$kernel_ver-r$kernel_rel" "$kernel_ver-r$kernel_rel" \
	"$base_ver-r$base_rel" "$audio_ver-r$audio_rel" "$desktop_ver-r$desktop_rel" \
	"$(printf 'P:postmarketos-base\nV:80-r0\nA:aarch64')"
mkdir "$tmp/out-pmos"
if PMOS_EXT4_SIZE_MIB=32 sh "$exporter" "$root_pmos" "$tmp/packages" \
	"$tmp/SOURCES" "$tmp/out-pmos" >/dev/null 2>&1; then
	fail "accepted leaked postmarketos-base package in Vanilla Alpine rootfs"
fi

echo "export-artifacts tests passed"
