# Sourced by /etc/profile (startplasmamobile sources it before Plasma starts).
#
# Put a dc1-owned config dir ahead of /etc/xdg so its autostart/ entries
# shadow same-named ones from other packages. It ships only Hidden=true
# autostart overrides, nothing else, so no other /etc/xdg file is shadowed.
case ":${XDG_CONFIG_DIRS:-}:" in
*:/usr/share/dc1/xdg-config:*) ;;
*) export XDG_CONFIG_DIRS="/usr/share/dc1/xdg-config:${XDG_CONFIG_DIRS:-/etc/xdg}" ;;
esac
