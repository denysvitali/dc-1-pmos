# Sourced by /etc/profile (startplasmamobile sources it before plasma_session).
# Put the dc1 KWin shim first in PATH so the Plasma session starts KWin
# without Xwayland; see /usr/libexec/dc1/wayland-only/kwin_wayland_wrapper.
case ":${PATH:-}:" in
	*:/usr/libexec/dc1/wayland-only:*) ;;
	*) PATH="/usr/libexec/dc1/wayland-only${PATH:+:$PATH}"; export PATH ;;
esac
