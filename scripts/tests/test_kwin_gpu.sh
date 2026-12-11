#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
sed 's|/sys/class/drm/|./drm/|g' "$root/aports/dc1-desktop/dc1-kwin-gpu.sh" > profile.sh

device() {
	mkdir -p "drm/$1/device" "drivers/$2"
	ln -s "$tmp/drivers/$2" "drm/$1/device/driver"
}

unset KWIN_DRM_DEVICES
device card0 udl
device card0-DVI-I-1 udl
device card2 mediatek-drm
. ./profile.sh
test -z "${KWIN_DRM_DEVICES:-}"
device renderD128 panfrost
device card3 gud
. ./profile.sh
test "$KWIN_DRM_DEVICES" = /dev/dri/renderD128:/dev/dri/card2:/dev/dri/card0:/dev/dri/card3
KWIN_DRM_DEVICES=/dev/dri/custom
. ./profile.sh
test "$KWIN_DRM_DEVICES" = /dev/dri/custom
unset KWIN_DRM_DEVICES
rm -r drm/card0 drm/card3
. ./profile.sh
test "$KWIN_DRM_DEVICES" = /dev/dri/renderD128:/dev/dri/card2
