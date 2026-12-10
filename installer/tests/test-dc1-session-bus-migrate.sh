#!/bin/sh
# dc1-session-bus-migrate moves the user dbus service from the OpenRC user
# default runlevel to boot (and drops the xdg-desktop-portal user service)
# only for the layout older images created, once per uid, and leaves every
# other layout alone. Offline; never touches real homes.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
helper=$here/../../aports/dc1-desktop/dc1-session-bus-migrate
postup=$here/../../aports/dc1-desktop/dc1-desktop.post-upgrade
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# Test homes belong to a desktop-range uid: ours, or 4242 when run as root.
uid=$(id -u)
gid=$(id -g)
[ "$uid" -ne 0 ] || { uid=4242; gid=4242; }
other=$((uid + 1))
[ "$other" -lt 60000 ] || fail "test uid out of range"

# The privilege drop is replaced by a stub that records the ids it was given.
cat >"$tmp/as-user" <<EOF
#!/bin/sh
echo "\$1 \$2" >>"$tmp/as-user.log"
shift 2
exec "\$@"
EOF
chmod +x "$tmp/as-user"

S=/etc/user/init.d
mkhome() { # mkhome NAME [old|new|none]
	h=$tmp/home/$1
	mkdir -p "$h/.config/rc/runlevels/default"
	case ${2:-old} in
	old)
		for s in dbus pipewire pipewire-pulse wireplumber xdg-desktop-portal; do
			ln -s "$S/$s" "$h/.config/rc/runlevels/default/$s"
		done ;;
	new)
		mkdir -p "$h/.config/rc/runlevels/boot"
		ln -s "$S/dbus" "$h/.config/rc/runlevels/boot/dbus"
		for s in pipewire pipewire-pulse wireplumber; do
			ln -s "$S/$s" "$h/.config/rc/runlevels/default/$s"
		done ;;
	esac
}
own() { [ "$(id -u)" -ne 0 ] || chown -hR "$uid:$gid" "$tmp/home/$1"; }

run() {
	DC1_PASSWD="$tmp/passwd" DC1_SESSION_BUS_STATE="$tmp/state" \
		DC1_SKEL="$tmp/skel" DC1_AS_USER="$tmp/as-user" sh "$helper"
}
target() { readlink "$tmp/home/$1/.config/rc/runlevels/$2" 2>/dev/null || echo none; }
snap() {
	(cd "$tmp/home" && find . | sort | while IFS= read -r f; do
		echo "$f $(stat -c '%a %u' "$f") $(readlink "$f" || true)"
	done)
}

mkhome alice old
mkhome bob new
mkhome carol old
ln -sf /usr/local/etc/user/init.d/dbus "$tmp/home/carol/.config/rc/runlevels/default/dbus"
mkhome dave old
mkdir -p "$tmp/home/dave/.config/rc/runlevels/boot"
ln -s "$S/dbus" "$tmp/home/dave/.config/rc/runlevels/boot/dbus"
mkhome erin old
ln -sf /opt/portal "$tmp/home/erin/.config/rc/runlevels/default/xdg-desktop-portal"
mkhome sys old
mkhome stranger old
mkhome noconfig none
rm -rf "$tmp/home/noconfig/.config"
for h in alice bob carol dave erin sys noconfig; do own "$h"; done
[ "$(id -u)" -ne 0 ] || chown -hR "$other:$other" "$tmp/home/stranger"
mkdir -p "$tmp/skel/.config/rc/runlevels/default"
ln -s "$S/dbus" "$tmp/skel/.config/rc/runlevels/default/dbus"
ln -s "$S/xdg-desktop-portal" "$tmp/skel/.config/rc/runlevels/default/xdg-desktop-portal"

{
	echo "root:x:0:0:root:/root:/bin/sh"
	echo "sys:x:999:999::$tmp/home/sys:/sbin/nologin"
	for n in alice bob carol dave erin noconfig; do
		echo "$n:x:$uid:$gid::$tmp/home/$n:/bin/sh"
	done
	echo "stranger:x:$other:$other::$tmp/home/stranger:/bin/sh"
	echo "nobody:x:65534:65534::$tmp/home/alice:/sbin/nologin"
} >"$tmp/passwd"

# Every listed home shares one uid here, so the marker for that uid would
# stop after the first converged home. Run per user instead.
one() { # one NAME: passwd with only that user
	grep "^$1:" "$tmp/passwd" >"$tmp/passwd.one"
	DC1_PASSWD="$tmp/passwd.one" DC1_SESSION_BUS_STATE="$tmp/state.$1" \
		DC1_SKEL="$tmp/skel" DC1_AS_USER="$tmp/as-user" sh "$helper"
}

# 1. Layout from older images: dbus moves to boot, the portal link goes,
#    audio services stay, a marker is written and the change is announced.
out=$(one alice)
[ "$(target alice boot/dbus)" = "$S/dbus" ] || fail "alice: dbus not in boot"
[ "$(target alice default/dbus)" = none ] || fail "alice: dbus still in default"
[ "$(target alice default/xdg-desktop-portal)" = none ] || fail "alice: portal kept"
for s in pipewire pipewire-pulse wireplumber; do
	[ "$(target alice "default/$s")" = "$S/$s" ] || fail "alice: $s lost"
done
[ "$(stat -c %u "$tmp/home/alice/.config/rc/runlevels/boot/dbus")" = "$(id -u)" ] ||
	fail "alice: link not owned by the user"
[ "$(stat -c %a "$tmp/home/alice/.config/rc/runlevels/boot")" = 755 ] ||
	fail "alice: boot dir mode"
[ -e "$tmp/state.alice/$uid" ] || fail "alice: no marker"
case $out in *"alice moves to one session D-Bus"*) ;; *) fail "alice: no notice" ;; esac
grep -qx "$uid $gid" "$tmp/as-user.log" || fail "alice: wrong ids for the drop"

# 2. Owner puts dbus back in default after the migration: kept.
mv "$tmp/home/alice/.config/rc/runlevels/boot/dbus" "$tmp/home/alice/.config/rc/runlevels/default/dbus"
before=$(snap)
one alice >/dev/null
[ "$(snap)" = "$before" ] || fail "alice: owner's later choice overridden"

# 3. Already converged (new image or manual switch): marker, no change.
before=$(snap)
out=$(one bob)
[ "$(snap)" = "$before" ] || fail "bob: converged home changed"
[ -e "$tmp/state.bob/$uid" ] || fail "bob: no marker"
[ -z "$out" ] || fail "bob: unexpected notice"

# 4. Unexpected layouts: untouched, no marker.
for n in carol dave; do
	before=$(snap)
	one "$n" >/dev/null
	[ "$(snap)" = "$before" ] || fail "$n: odd layout changed"
	[ ! -e "$tmp/state.$n/$uid" ] || fail "$n: marker for untouched home"
done

# 5. A portal link that is not ours stays.
one erin >/dev/null
[ "$(target erin boot/dbus)" = "$S/dbus" ] || fail "erin: dbus not moved"
[ "$(target erin default/xdg-desktop-portal)" = /opt/portal ] || fail "erin: foreign portal link removed"

# 6. System uids, nobody, a home owned by someone else and a home without
#    OpenRC user config are skipped; skel is migrated once.
: >"$tmp/as-user.log"
before=$(snap)
run >/dev/null
for n in sys stranger; do
	[ "$(target "$n" default/dbus)" = "$S/dbus" ] || fail "$n: skipped user changed"
done
[ ! -e "$tmp/state/999" ] && [ ! -e "$tmp/state/65534" ] && [ ! -e "$tmp/state/$other" ] ||
	fail "marker for a skipped uid"
[ "$(readlink "$tmp/skel/.config/rc/runlevels/boot/dbus")" = "$S/dbus" ] || fail "skel not migrated"
[ ! -e "$tmp/skel/.config/rc/runlevels/default/xdg-desktop-portal" ] || fail "skel portal kept"
[ -e "$tmp/state/skel" ] || fail "skel: no marker"
! grep -q "^$other " "$tmp/as-user.log" || fail "dropped to a uid that does not own its home"

# 7. Not root and no test passwd: nothing happens (never touch real homes).
if [ "$(id -u)" -ne 0 ]; then
	env -u DC1_PASSWD DC1_SESSION_BUS_STATE="$tmp/state.real" DC1_SKEL="$tmp/skel" \
		DC1_AS_USER=/bin/false sh "$helper"
	[ ! -e "$tmp/state.real" ] || fail "non-root run touched state"
fi

# 8. No writable marker store: nothing changes.
mkhome frank old
own frank
echo "frank:x:$uid:$gid::$tmp/home/frank:/bin/sh" >"$tmp/passwd.one"
: >"$tmp/notadir"
DC1_PASSWD="$tmp/passwd.one" DC1_SESSION_BUS_STATE="$tmp/notadir/x" \
	DC1_SKEL="$tmp/skel" DC1_AS_USER="$tmp/as-user" sh "$helper"
[ "$(target frank default/dbus)" = "$S/dbus" ] || fail "frank: migrated without a marker store"

# 9. post-upgrade never fails because of the helper (rc-update stubbed).
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/rc-update"
printf '#!/bin/sh\nexit 1\n' >"$tmp/failing"
chmod +x "$tmp/bin/rc-update" "$tmp/failing"
PATH="$tmp/bin:$PATH" DC1_SDDM_CONF_DIR="$tmp/sddm.conf.d" DC1_SESSION_BUS_MIGRATE="$tmp/failing" sh "$postup" ||
	fail "post-upgrade failed with a failing helper"

# 10. The real as_user path: its inline Python must compile. A stub python3
# records the -c program (the real one needs root for setgid/setuid).
mkhome grace old
own grace
echo "grace:x:$uid:$gid::$tmp/home/grace:/bin/sh" >"$tmp/passwd.one"
real_python=$(command -v python3)
mkdir -p "$tmp/pybin"
cat >"$tmp/pybin/python3" <<EOS
#!/bin/sh
[ "\$1" = -I ] && [ "\$2" = -c ] && printf '%s' "\$3" >"$tmp/as-user.py"
exit 1
EOS
chmod +x "$tmp/pybin/python3"
PATH="$tmp/pybin:$PATH" DC1_PASSWD="$tmp/passwd.one" \
	DC1_SESSION_BUS_STATE="$tmp/state10" DC1_SKEL="$tmp/skel" sh "$helper"
[ -s "$tmp/as-user.py" ] || fail "as_user did not run python3"
"$real_python" -I -c 'import sys; compile(open(sys.argv[1]).read(), "as_user", "exec")' \
	"$tmp/as-user.py" || fail "as_user Python does not compile"
[ "$(target grace default/dbus)" = "$S/dbus" ] || fail "grace: migrated although as_user failed"

echo "dc1-session-bus-migrate: ok"
