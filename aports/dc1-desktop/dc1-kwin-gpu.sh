# Sourced by /etc/profile (startplasmamobile sources it before KWin starts).
#
# Make KWin use the Mali render node as its primary GPU. Without this, KWin
# opens a "KMS fallback" render device on the display-only mediatek-drm card
# (/dev/udmabuf, which would otherwise stand in for it, is root:kvm 0660 and
# not available to the session) and prefers it because it drives the panel.
# Its linux-dmabuf v6 feedback then lists that card first, Mesa looks for a
# render node on it, finds none, and every Wayland client (plasmashell,
# Settings, apps) silently falls back to llvmpipe software rendering.
# KWIN_DRM_DEVICES is read in order:
# the first entry selects the render device, the display card is still driven.
_dc1_render=
_dc1_display=
_dc1_usb=
for _dc1_node in /sys/class/drm/card[0-9]* /sys/class/drm/renderD[0-9]*; do
	case "${_dc1_node##*/}" in *-*) continue ;; esac
	[ -e "$_dc1_node/device/driver" ] || continue
	_dc1_driver=$(readlink "$_dc1_node/device/driver")
	case "${_dc1_driver##*/}:${_dc1_node##*/}" in
		panfrost:renderD*) _dc1_render=/dev/dri/${_dc1_node##*/} ;;
		mediatek-drm:card*) _dc1_display=/dev/dri/${_dc1_node##*/} ;;
		udl:card*|gud:card*) _dc1_usb="$_dc1_usb:/dev/dri/${_dc1_node##*/}" ;;
	esac
done
if [ -n "$_dc1_render" ] && [ -n "$_dc1_display" ] && [ -z "${KWIN_DRM_DEVICES:-}" ]; then
	export KWIN_DRM_DEVICES="$_dc1_render:$_dc1_display$_dc1_usb"
fi
unset _dc1_render _dc1_display _dc1_usb _dc1_node _dc1_driver
