#!/bin/sh
# Build the DC-1 Vanilla Alpine packages (linux-dc1, eudev, dc1-base, dc1-audio,
# plasma-nm, plasma-keyboard, plasma-mobile, dc1-desktop) inside a clean native aarch64 Alpine edge build chroot using
# standard abuild. No pmbootstrap, no pmaports, no deployment targets.
set -eu

usage() {
	echo "usage: $0 WORK_DIRECTORY" >&2
	exit 2
}

[ "$#" -eq 1 ] || usage
case "$1" in
	""|/|/dev|/dev/*) echo "refusing unsafe work directory: $1" >&2; exit 2 ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
aports_dir="$repo_dir/aports"
. "$script_dir/versions.env"

work_dir=$(mkdir -p -- "$1" && CDPATH= cd -- "$1" && pwd)
bootstrap_dir="$work_dir/apk-bootstrap"
chroot_dir="$work_dir/chroot-build"
pkg_dir="$work_dir/packages"
dist_dir="$work_dir/cache_distfiles"
ccache_dir="$work_dir/cache_ccache"
apk_cache="$work_dir/cache_apk_aarch64"
abuild_dir="$work_dir/config_abuild"

mkdir -p "$pkg_dir/aports/aarch64" "$dist_dir" "$ccache_dir" "$apk_cache" "$abuild_dir"

# Phase timings for CI (build-rootfs.sh truncates the file; read by the
# workflow's timing annotation). Never part of a release artifact.
timing_file="$work_dir/build-timings.txt"
phase_start=$(date +%s)
phase_done() {
	now=$(date +%s)
	echo "$1 $((now - phase_start))s" >>"$timing_file"
	phase_start=$now
}

# Bootstrap verified apk.static from Alpine edge signed index.
apk_static="$bootstrap_dir/apk.static"
if [ ! -x "$apk_static" ]; then
	rm -rf "$bootstrap_dir"
	mkdir -p "$bootstrap_dir"
	python3 "$script_dir/bootstrap-alpine-apk.py" "$bootstrap_dir" >/dev/null
fi

apkbuild_field() {
	awk -F= -v field="$2" '$1 == field { gsub(/"/, "", $2); print $2; exit }' "$1"
}

# Check which recipes actually need building (unchanged pkgver-pkgrel APKs in
# the cached repo are reused to preserve byte-identical release artifacts).
to_build=""
for pkg in linux-dc1 eudev dc1-base dc1-audio plasma-nm plasma-keyboard plasma-mobile dc1-desktop; do
	apkbuild="$aports_dir/$pkg/APKBUILD"
	[ -f "$apkbuild" ] || { echo "missing $apkbuild" >&2; exit 1; }
	ver=$(apkbuild_field "$apkbuild" pkgver)
	rel=$(apkbuild_field "$apkbuild" pkgrel)
	arch=$(apkbuild_field "$apkbuild" arch)
	# A partial cache restore can omit a split package even when the main
	# APK exists. Require every output exported by export-artifacts.sh.
	case "$pkg" in
		linux-dc1) outputs="linux-dc1 linux-dc1-modules" ;;
		eudev) outputs="eudev eudev-libs eudev-openrc eudev-hwids eudev-dev" ;;
		*) outputs=$pkg ;;
	esac
	for output in $outputs; do
		expected="$pkg_dir/aports/aarch64/$output-$ver-r$rel.apk"
		[ -f "$expected" ] && [ -s "$expected" ] && continue
		echo "missing cached package: ${expected##*/}"
		to_build="$to_build $pkg"
		continue 2
	done
	echo "reusing cached package: $pkg-$ver-r$rel ($arch)"
done

if [ -z "$to_build" ]; then
	echo "all DC-1 packages already cached in $pkg_dir/aports/aarch64"
	exit 0
fi

# Prefetch and verify kernel distfile if linux-dc1 needs building.
case " $to_build " in
	*" linux-dc1 "*)
		sh "$script_dir/prefetch-kernel-distfile.sh" "$dist_dir"
		;;
esac

# Create clean Alpine edge build chroot (never reused across runs).
rm -rf "$chroot_dir"
mkdir -p "$chroot_dir/etc/apk/keys" "$chroot_dir/etc/apk" "$chroot_dir/var/cache/apk"
cp -a "$script_dir/alpine-keys/"*.pub "$chroot_dir/etc/apk/keys/"
cat > "$chroot_dir/etc/apk/repositories" <<'EOF'
https://dl-cdn.alpinelinux.org/alpine/edge/main
https://dl-cdn.alpinelinux.org/alpine/edge/community
EOF

"$apk_static" --root "$chroot_dir" --initdb --arch aarch64 \
	--cache-dir "$apk_cache" \
	add alpine-base alpine-sdk ccache sudo

cp /etc/resolv.conf "$chroot_dir/etc/resolv.conf"
phase_done chroot-bootstrap

# Mount virtual filesystems and persistent caches into the chroot.
cleanup_mounts() {
	for m in \
		"$chroot_dir/home/builder/aports" \
		"$chroot_dir/home/builder/packages" \
		"$chroot_dir/home/builder/.abuild" \
		"$chroot_dir/var/cache/distfiles" \
		"$chroot_dir/var/cache/ccache" \
		"$chroot_dir/var/cache/apk" \
		"$chroot_dir/dev/pts" \
		"$chroot_dir/dev" \
		"$chroot_dir/sys" \
		"$chroot_dir/proc"; do
		umount -lf "$m" 2>/dev/null || true
	done
}
trap cleanup_mounts EXIT

mkdir -p \
	"$chroot_dir/home/builder/aports" \
	"$chroot_dir/home/builder/packages" \
	"$chroot_dir/home/builder/.abuild" \
	"$chroot_dir/var/cache/distfiles" \
	"$chroot_dir/var/cache/ccache" \
	"$chroot_dir/var/cache/apk"

mount -t proc proc "$chroot_dir/proc"
mount -t sysfs sysfs "$chroot_dir/sys"
mount --bind /dev "$chroot_dir/dev"
mkdir -p "$chroot_dir/dev/pts"
mount -t devpts devpts "$chroot_dir/dev/pts"
mount --bind "$apk_cache" "$chroot_dir/var/cache/apk"
mount --bind "$dist_dir" "$chroot_dir/var/cache/distfiles"
mount --bind "$ccache_dir" "$chroot_dir/var/cache/ccache"
mount --bind "$pkg_dir" "$chroot_dir/home/builder/packages"
mount --bind "$abuild_dir" "$chroot_dir/home/builder/.abuild"
cp -a "$aports_dir/." "$chroot_dir/home/builder/aports/"

# Create builder user and ensure a persistent local abuild signing keypair.
chroot "$chroot_dir" /usr/bin/env -i \
	PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
	SHELL=/bin/sh \
	/bin/sh -eu <<'EOF'
if ! id builder >/dev/null 2>&1; then
	adduser -D -u 1000 -s /bin/sh builder
fi
addgroup builder abuild 2>/dev/null || true
echo "builder ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder
chown -R 1000:1000 /home/builder /var/cache/ccache /var/cache/distfiles
if [ ! -f /home/builder/.abuild/abuild.conf ]; then
	existing_key=$(ls /home/builder/.abuild/*.rsa 2>/dev/null | head -n 1 || true)
	if [ -n "$existing_key" ]; then
		printf 'PACKAGER_PRIVKEY="%s"\n' "$existing_key" > /home/builder/.abuild/abuild.conf
		chown 1000:1000 /home/builder/.abuild/abuild.conf
	else
		su -s /bin/sh - builder -c 'abuild-keygen -a -n'
	fi
fi
cp -f /home/builder/.abuild/*.rsa.pub /etc/apk/keys/
if ! grep -qxF '/home/builder/packages/aports' /etc/apk/repositories; then
	echo '/home/builder/packages/aports' >> /etc/apk/repositories
fi
EOF

phase_done chroot-setup

as_builder() {
	chroot "$chroot_dir" /usr/bin/env -i \
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		SHELL=/bin/sh \
		su -s /bin/sh - builder -c "export CCACHE_DIR=/var/cache/ccache; $1"
}

# Build requested recipes in dependency order.
for pkg in $to_build; do
	echo "=== Building $pkg ==="
	[ "$pkg" != linux-dc1 ] || as_builder 'ccache -z >/dev/null' || :
	chroot "$chroot_dir" /usr/bin/env -i \
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		SHELL=/bin/sh \
		su -s /bin/sh - builder -c "
			set -eu
			export CCACHE_DIR=/var/cache/ccache
			export SRCDEST=/var/cache/distfiles
			export REPODEST=/home/builder/packages
			export SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH
			cd /home/builder/aports/$pkg
			abuild -r
		"
	phase_done "build:$pkg"
	if [ "$pkg" = linux-dc1 ]; then
		as_builder 'ccache --print-stats' | awk '
			$1 ~ /^(direct_cache_hit|preprocessed_cache_hit|cache_miss|files_in_cache|cache_size_kibibyte)$/ {
				printf "%s%s=%s", sep, $1, $2; sep=" "
			}
			END { print "" }' | sed 's/^/ccache:linux-dc1 /' >>"$timing_file" || :
	fi
done

cleanup_mounts
trap - EXIT
rm -rf "$chroot_dir"
echo "built DC-1 packages into $pkg_dir/aports/aarch64"
