#!/bin/sh
# Legacy postmarketOS only. Vanilla Alpine ships Plasma Mobile as its desktop.
# Remove the Plasma Mobile session added by plasma-mobile-install.sh (root).
# Switches the owner's next login back to GNOME first; user data is kept.
set -eu
case "$(grep '^ID=' /etc/os-release 2>/dev/null)" in
	ID=postmarketos|ID='"postmarketos"'|ID="'postmarketos'") ;;
	*) echo "This helper is for legacy postmarketOS only. Vanilla Alpine ships Plasma Mobile." >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
for f in /var/lib/AccountsService/users/*; do
	[ -f "$f" ] && sed -i 's/^Session=plasma-mobile$/Session=gnome/' "$f"
done
fingerprint=/etc/pam.d/kde-fingerprint
backup=/etc/pam.d/kde-fingerprint.dc1-original
# Restore only our own override; preserve any administrator replacement.
if [ -f "$backup" ] && grep -qx '# DC-1: no fingerprint reader; password authentication uses /etc/pam.d/kde.' "$fingerprint"; then
    mv "$backup" "$fingerprint"
fi
apk del postmarketos-ui-plasma-mobile plasma-keyboard
echo "Plasma Mobile removed; next login uses GNOME"
