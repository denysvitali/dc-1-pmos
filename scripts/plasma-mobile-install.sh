#!/bin/sh
# Legacy postmarketOS only. Vanilla Alpine ships Plasma Mobile as its desktop.
# Add a Plasma Mobile session to an installed DC-1 (run on the tablet as root).
#
# Additive: GNOME stays installed and remains the default session. Afterwards
# the owner picks a session with `dc1-session --now plasma-mobile` and
# returns with `dc1-session --now gnome`. Removal: scripts/plasma-mobile-remove.sh.
set -eu
case "$(grep '^ID=' /etc/os-release 2>/dev/null)" in
	ID=postmarketos|ID='"postmarketos"'|ID="'postmarketos'") ;;
	*) echo "This helper is for legacy postmarketOS only. Vanilla Alpine ships Plasma Mobile." >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

# postmarketos-ui-plasma-mobile: pmOS Plasma Mobile meta package (KWin,
# plasma-mobile shell, plasma-nm, plasma-settings, Waydroid integration,
# lock-on-start). plasma-keyboard: the touch keyboard Plasma Mobile 6.8 uses.
apk add postmarketos-ui-plasma-mobile plasma-keyboard

# The DC-1 has no fingerprint reader. Keep an explicit deny-only PAM service:
# deleting kde-fingerprint could fall back to PAM's "other" service.
# Preserve the original so removing this optional desktop restores it.
fingerprint=/etc/pam.d/kde-fingerprint
backup=/etc/pam.d/kde-fingerprint.dc1-original
if [ -f "$fingerprint" ] && [ ! -e "$backup" ]; then
    cp -p "$fingerprint" "$backup"
fi
cat > "$fingerprint" <<'PAM'
# DC-1: no fingerprint reader; password authentication uses /etc/pam.d/kde.
auth requisite pam_deny.so
account requisite pam_deny.so
password requisite pam_deny.so
session requisite pam_deny.so
PAM
chmod 644 "$fingerprint"

# The orientation bridge (device package >= 1-r117) exits with status 3 under
# KWin; older units keep restarting once a second during a Plasma session.
if ! grep -q RestartPreventExitStatus=3 /usr/lib/systemd/user/dc1-orientation.service; then
	echo "warning: device-daylight-jagar < 1-r117; dc1-orientation will loop under Plasma" >&2
fi

# pmOS ships /etc/xdg/kscreenlockerrc with LockOnStart=true, so every login
# begins at the lock screen asking for the account password as a PIN, and
# kscreenlocker's defaults lock again after 5 idle minutes and on resume.
# gdm autologin is this device's trust boundary and the GNOME session does
# not lock on its own, so match that for every existing owner account.
# ~/.config outranks /etc/xdg.
for home in /home/*; do
	[ -d "$home" ] || continue
	u=$(stat -c %U "$home")
	[ -f "$home/.config/kscreenlockerrc" ] && continue
	install -d -o "$u" -g "$u" "$home/.config"
	printf '[Daemon]\nLockOnStart=false\nAutolock=false\nLockOnResume=false\n' \
		>"$home/.config/kscreenlockerrc"
	chown "$u:$u" "$home/.config/kscreenlockerrc"
done

[ -f /usr/share/wayland-sessions/plasma-mobile.desktop ] || {
	echo "plasma-mobile.desktop missing after install" >&2; exit 1; }
echo "Plasma Mobile installed. As the owner: dc1-session --now plasma-mobile"
