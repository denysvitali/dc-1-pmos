#!/bin/sh
# Exercise cache selection without bootstrapping Alpine or running a build.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cache=$tmp/work/packages/aports/aarch64
mkdir -p "$cache" "$tmp/work/apk-bootstrap" "$tmp/scripts"
cp "$here/../build-packages.sh" "$here/../versions.env" "$tmp/scripts/"
ln -s "$here/../alpine-keys" "$tmp/scripts/alpine-keys"
# Stop at the first external build step if any recipe needs rebuilding.
printf 'exit 42\n' >"$tmp/scripts/prefetch-kernel-distfile.sh"
printf '#!/bin/sh\nexit 42\n' >"$tmp/work/apk-bootstrap/apk.static"
chmod +x "$tmp/work/apk-bootstrap/apk.static"

for pkg in linux-dc1 eudev dc1-base dc1-audio plasma-nm plasma-keyboard plasma-mobile dc1-desktop; do
	mkdir -p "$tmp/aports/$pkg"
	printf 'pkgver=2\npkgrel=3\narch="aarch64"\n' >"$tmp/aports/$pkg/APKBUILD"
	echo cached >"$cache/$pkg-2-r3.apk"
done
splits="linux-dc1-modules eudev-libs eudev-openrc eudev-hwids eudev-dev"
for pkg in $splits; do echo cached >"$cache/$pkg-2-r3.apk"; done

select_packages() {
	sh "$tmp/scripts/build-packages.sh" "$tmp/work" >"$tmp/log"
}
select_packages
grep -q 'all DC-1 packages already cached' "$tmp/log"
for pkg in $splits dc1-base; do
	mv "$cache/$pkg-2-r3.apk" "$cache/$pkg-2-r2.apk"
	rc=0
	select_packages || rc=$?
	[ "$rc" = 42 ] && grep -qxF "missing cached package: $pkg-2-r3.apk" "$tmp/log" ||
		{ cat "$tmp/log" >&2; echo "unexpected cache result for $pkg" >&2; exit 1; }
	mv "$cache/$pkg-2-r2.apk" "$cache/$pkg-2-r3.apk"
done
echo "package cache tests passed"
