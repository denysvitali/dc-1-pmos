#!/bin/sh
# Turn an installed Vanilla Alpine root filesystem into the published artifact set.
#
# Split out of build-rootfs.sh so it can be exercised offline against a
# synthetic tree (tests/test_export_artifacts.sh). Writes files below
# OUTPUT_DIRECTORY and nothing else.
set -eu

usage() {
	echo "usage: $0 ROOTFS_DIR PACKAGES_DIR SOURCES_FILE OUTPUT_DIR" >&2
	exit 2
}

[ "$#" -eq 4 ] || usage
rootfs_dir=$1
packages_dir=$2
sources_file=$3
output_dir=$4

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$script_dir/versions.env"

fail() { echo "artifact export failed: $*" >&2; exit 1; }

[ -d "$rootfs_dir" ] || fail "rootfs directory missing: $rootfs_dir"
[ -d "$packages_dir" ] || fail "package directory missing: $packages_dir"
[ -f "$sources_file" ] || fail "source manifest missing: $sources_file"
[ -d "$output_dir" ] || fail "output directory missing: $output_dir"
[ -z "$(find "$output_dir" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
	fail "output directory must be empty: $output_dir"

as_root() {
	if [ "$(id -u)" -eq 0 ] || [ -r "$rootfs_dir/etc/os-release" ]; then
		"$@"
	elif command -v sudo >/dev/null; then
		sudo -n "$@"
	else
		fail "cannot read $rootfs_dir and no non-interactive sudo is available"
	fi
}

reclaim_outputs() {
	[ "$(id -u)" -ne 0 ] || return 0
	find "$output_dir" ! -user "$(id -un)" -print -quit 2>/dev/null |
		grep -q . || return 0
	sudo -n chown -R "$(id -u):$(id -g)" "$output_dir"
}

magic() { od -An -v -tx1 -N"$2" "$1" | tr -d ' \n'; }

# Optional phase timings (build-rootfs.sh sets DC1_TIMING_FILE).
phase_start=$(date +%s)
phase_done() {
	now=$(date +%s)
	[ -z "${DC1_TIMING_FILE:-}" ] ||
		echo "export:$1 $((now - phase_start))s" >>"$DC1_TIMING_FILE"
	phase_start=$now
}

as_root python3 "$script_dir/make-rootfs-archive.py" \
	--source "$rootfs_dir" \
	--archive "$output_dir/jagar-rootfs.tar.gz" \
	--inventory "$output_dir/FILES.tsv" \
	--epoch "$SOURCE_DATE_EPOCH"
phase_done rootfs-tar-gz

# Export kernel image and mainline DTB for dtbswap boot-image assembly.
kernel_release_file="$rootfs_dir/usr/share/kernel/dc1/kernel.release"
[ -s "$kernel_release_file" ] || fail "kernel package recorded no kernel.release"
kernel_release=$(cat "$kernel_release_file")

mkdir "$output_dir/boot"
cp "$rootfs_dir/boot/vmlinuz" "$output_dir/boot/Image.gz"
cp "$rootfs_dir/boot/dtbs/mediatek/mt8781-daylight-jagar.dtb" \
	"$output_dir/boot/mt8781-daylight-jagar.dtb"
[ "$(magic "$output_dir/boot/Image.gz" 2)" = 1f8b ] ||
	fail "exported kernel is not gzip-compressed"
[ "$(magic "$output_dir/boot/mt8781-daylight-jagar.dtb" 4)" = d00dfeed ] ||
	fail "exported DTB has no FDT magic"

# Build ext4 rootfs image labelled jagar-root.
ext4_result=$(as_root env SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
	sh "$script_dir/make-ext4-image.sh" \
	"$rootfs_dir" "$output_dir/jagar-rootfs.ext4" jagar-root)
echo "$ext4_result"
phase_done ext4
ext4_uuid=${ext4_result##*uuid=}
case "$ext4_uuid" in
	????????-????-????-????-????????????) : ;;
	*) fail "could not read back the filesystem UUID" ;;
esac
reclaim_outputs
zstd -q -12 -T0 --rm "$output_dir/jagar-rootfs.ext4"
[ -s "$output_dir/jagar-rootfs.ext4.zst" ] ||
	fail "ext4 image compression produced nothing"
phase_done ext4-zstd

# Publish the runtime packages by exact pkgver-pkgrel and assert parity with
# the installed database in the rootfs. eudev's runtime subpackages move with
# the patched eudev: eudev-openrc and eudev-hwids install_if an exact eudev
# version, so publishing eudev alone would let apk drop Alpine's copies.
aports="$script_dir/../aports"
apkbuild_field() {
	awk -F= -v field="$2" '
		$1 == field { gsub(/"/, "", $2); print $2; exit }
	' "$1"
}

installed_db="$rootfs_dir/lib/apk/db/installed"
as_root [ -s "$installed_db" ] ||
	fail "no installed package database at $installed_db"

mkdir "$output_dir/packages"
package_provenance=""
for package in linux-dc1 linux-dc1-modules dc1-base dc1-audio eudev eudev-libs eudev-openrc eudev-hwids plasma-nm plasma-keyboard plasma-mobile dc1-desktop; do
	recipe=$package
	case "$package" in
		*-modules) recipe=${package%-modules} ;;
		eudev-*) recipe=eudev ;;
	esac
	apkbuild="$aports/$recipe/APKBUILD"
	[ -f "$apkbuild" ] || fail "missing recipe APKBUILD: $apkbuild"
	pkgver=$(apkbuild_field "$apkbuild" pkgver)
	pkgrel=$(apkbuild_field "$apkbuild" pkgrel)
	[ -n "$pkgver" ] && [ -n "$pkgrel" ] ||
		fail "could not read pkgver/pkgrel for $package"
	wanted="$package-$pkgver-r$pkgrel.apk"
	built=$(find "$packages_dir" -type f -name "$wanted" -print -quit)
	[ -n "$built" ] ||
		fail "no $wanted in the local package repository (stale cache?)"
	cp -p "$built" "$output_dir/packages/$wanted"

	installed=$(as_root awk -v pkg="$package" '
		/^P:/ { p = substr($0, 3) }
		/^V:/ && p == pkg { print substr($0, 3); exit }
	' "$installed_db")
	[ -n "$installed" ] ||
		fail "package $package is not recorded in the rootfs database"
	[ "$installed" = "$pkgver-r$pkgrel" ] ||
		fail "rootfs holds $package $installed but the release ships $pkgver-r$pkgrel"
	if [ "$package" = linux-dc1 ]; then
		apk_vmlinuz=$(mktemp)
		trap 'rm -f "$apk_vmlinuz"' EXIT HUP INT TERM
		tar -xOzf "$output_dir/packages/$wanted" boot/vmlinuz >"$apk_vmlinuz" 2>/dev/null ||
			fail "cannot extract boot/vmlinuz from $wanted"
		cmp -s "$apk_vmlinuz" "$rootfs_dir/boot/vmlinuz" ||
			fail "$wanted contains a different vmlinuz than the installed rootfs"
		rm -f "$apk_vmlinuz"
		trap - EXIT HUP INT TERM
	elif [ "$package" = linux-dc1-modules ]; then
		as_root python3 "$script_dir/verify-kernel-modules.py" \
			"$output_dir/packages/$wanted" "$rootfs_dir" ||
			fail "kernel modules APK and rootfs differ"
	fi
	key=$(printf '%s' "$package" | tr '-' '_')
	package_provenance="${package_provenance}package_${key}=${wanted}
"
done

# Published but not installed in the rootfs: eudev-dev pins eudev-libs to its
# exact version, so a system with development headers could not upgrade to
# the patched eudev-libs without the matching eudev-dev.
for package in eudev-dev; do
	apkbuild="$aports/eudev/APKBUILD"
	pkgver=$(apkbuild_field "$apkbuild" pkgver)
	pkgrel=$(apkbuild_field "$apkbuild" pkgrel)
	[ -n "$pkgver" ] && [ -n "$pkgrel" ] ||
		fail "could not read pkgver/pkgrel for $package"
	wanted="$package-$pkgver-r$pkgrel.apk"
	built=$(find "$packages_dir" -type f -name "$wanted" -print -quit)
	[ -n "$built" ] ||
		fail "no $wanted in the local package repository (stale cache?)"
	cp -p "$built" "$output_dir/packages/$wanted"
	key=$(printf '%s' "$package" | tr '-' '_')
	package_provenance="${package_provenance}package_${key}=${wanted}
"
done

as_root awk '
	/^P:/ { p = substr($0, 3) }
	/^V:/ { v = substr($0, 3) }
	/^$/ && p != "" { print p "\t" v; p = ""; v = "" }
	END { if (p != "") print p "\t" v }
' "$installed_db" | LC_ALL=C sort > "$output_dir/PACKAGES.tsv"
[ -s "$output_dir/PACKAGES.tsv" ] || fail "no installed packages recorded"

for forbidden in \
	etc/wpa_supplicant/wpa_supplicant.conf \
	etc/NetworkManager/system-connections; do
	if as_root test -e "$rootfs_dir/$forbidden"; then
		if as_root test -d "$rootfs_dir/$forbidden"; then
			[ -z "$(as_root find "$rootfs_dir/$forbidden" -mindepth 1 -print -quit)" ] ||
				fail "rootfs contains credential directory contents: $forbidden"
		else
			fail "rootfs contains credential-like file: $forbidden"
		fi
	fi
done
if as_root find "$rootfs_dir" -xdev \
	\( -name 'authorized_keys' -o -name 'id_rsa' -o -name 'id_ed25519' -o -name '*.rsa' \) \
	-print -quit | grep -q .; then
	fail "rootfs contains a private key or authorized_keys"
fi

# Verify no postmarketOS packages leaked into the Vanilla Alpine rootfs.
if grep -q '^postmarketos-' "$output_dir/PACKAGES.tsv"; then
	fail "Vanilla Alpine rootfs contains unexpected postmarketos-* packages"
fi

cp "$sources_file" "$output_dir/SOURCES"
if [ -n "${DC1_SOURCE_VERSION:-}" ]; then
	repo_commit=$DC1_SOURCE_VERSION
elif git -C "$script_dir/.." rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	repo_commit=$(git -C "$script_dir/.." rev-parse --short HEAD)
	if ! git -C "$script_dir/.." diff --quiet --ignore-submodules HEAD -- 2>/dev/null; then
		repo_commit="${repo_commit}-dirty"
	fi
else
	repo_commit=unknown
fi
cat > "$output_dir/PROVENANCE" <<EOF
device=daylight-jagar
distro=alpine-edge
init=openrc
desktop=plasma-mobile
flash_method=none
boot_image_included=false
deployable=rootfs-image-only
installer_version=$repo_commit
hardware_verified=false
build_user=dc1
kernel_release=$kernel_release
ext4_label=jagar-root
ext4_uuid=$ext4_uuid
source_date_epoch=$SOURCE_DATE_EPOCH
${package_provenance}
EOF

(
	cd "$output_dir"
	find . -type f ! -name SHA256SUMS -print | sed 's|^\./||' | LC_ALL=C sort |
		while IFS= read -r rel; do sha256sum "$rel"; done
) > "$output_dir/SHA256SUMS"
(cd "$output_dir" && sha256sum -c SHA256SUMS >/dev/null)
reclaim_outputs
echo "exported Vanilla Alpine artifacts to $output_dir"
