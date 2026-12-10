# Sourced by /etc/profile (startplasmamobile sources it before Plasma starts).
#
# plasma-mobile-envmanager pins LookAndFeelPackage=org.kde.breeze.mobile, and
# startplasma copies that package's contents/defaults into
# ~/.config/kdedefaults, which outranks /etc/xdg. dc1-desktop therefore ships
# a package with the same id under /usr/share/dc1/xdg-data that selects the
# Vellum colour scheme, Plasma theme, wallpaper and splash. Prepending the
# directory makes KPackage find it before the stock package. The session bus
# reads it too, for the obexd activation file that leaves out the phonebook
# plugins (they would start evolution-data-server and GNOME Online Accounts).
case ":${XDG_DATA_DIRS:-}:" in
*:/usr/share/dc1/xdg-data:*) ;;
*) export XDG_DATA_DIRS="/usr/share/dc1/xdg-data:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}" ;;
esac

# startplasma regenerates ~/.config/kdedefaults only when the package name in
# kdedefaults/package changes, and the id is unchanged here. Drop that marker
# once per look revision so the next Plasma start rewrites the defaults; the
# user's own choices in ~/.config are untouched.
_dc1_look_rev=1
if [ -n "${HOME:-}" ] && [ -w "$HOME" ] && \
	[ -f "$HOME/.config/kdedefaults/package" ]; then
	_dc1_look_stamp=$HOME/.local/state/dc1/look-revision
	if [ "$(cat "$_dc1_look_stamp" 2>/dev/null)" != "$_dc1_look_rev" ] &&
		mkdir -p "${_dc1_look_stamp%/*}" 2>/dev/null; then
		rm -f "$HOME/.config/kdedefaults/package" &&
			printf '%s\n' "$_dc1_look_rev" > "$_dc1_look_stamp"
	fi
	unset _dc1_look_stamp
fi
unset _dc1_look_rev
