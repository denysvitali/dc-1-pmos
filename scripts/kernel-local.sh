#!/bin/sh
# Build the pinned linux-dc1 Alpine kernel package; optionally install locally and reboot.
set -eu

usage() {
	echo "usage: $0 build|install|build-install [--reboot]" >&2
	exit 2
}

action=${1:-build}
[ "$#" -eq 0 ] || shift
reboot=no
if [ "${1:-}" = --reboot ]; then reboot=yes; shift; fi
[ "$#" -eq 0 ] || usage
case "$action" in build|install|build-install) ;; *) usage ;; esac
[ "$action:$reboot" != build:yes ] || usage

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# The rollback confirmation unit only runs on legacy systemd installations.
if [ "$action" != build ]; then
	python3 "$repo/scripts/kernel-local-install.py" check-host
fi
work=${DC1_KERNEL_WORK:-$repo/work/alpine}
mkdir -p "$work"
work=$(CDPATH= cd -- "$work" && pwd)

package=linux-dc1
recipe="$repo/aports/$package/APKBUILD"
version=$(awk -F= '$1=="pkgver" {print $2}' "$recipe")
release=$(awk -F= '$1=="pkgrel" {print $2}' "$recipe")
apk="$work/packages/aports/aarch64/$package-$version-r$release.apk"
modules_apk="$work/packages/aports/aarch64/$package-modules-$version-r$release.apk"

if [ "$action" != install ]; then
	sudo sh "$repo/scripts/build-packages.sh" "$work"
fi

[ -f "$apk" ] || { echo "missing package: $apk" >&2; exit 1; }
[ -f "$modules_apk" ] || { echo "missing package: $modules_apk" >&2; exit 1; }
echo "Kernel package: $apk"
echo "Modules package: $modules_apk"

if [ "$action" != build ]; then
	(cd "$repo/boot/mkboot" && go build -o mkboot .)
	sudo python3 "$repo/scripts/kernel-local-install.py" install "$repo" "$apk" \
		"$work/config_abuild"
	if [ "$reboot" = yes ]; then
		echo "Verified local kernel staged; rebooting."
		sudo reboot
	fi
fi
