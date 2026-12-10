#!/bin/sh
# dc1-desktop.post-upgrade folds a packaged 10-dc1.conf.apk-new into the
# owner's file, keeping the provisioned autologin User=, and never leaves the
# extra file in sddm.conf.d (SDDM reads every file there).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../../aports/dc1-desktop/dc1-desktop.post-upgrade
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
# rc-update is not available offline; stub it.
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/rc-update"
chmod +x "$tmp/bin/rc-update"

packaged() {
	printf '[General]\nDisplayServer=wayland\nNew=1\n\n[Autologin]\nUser=dc1\nSession=plasma-mobile\n'
}

run() {
	PATH="$tmp/bin:$PATH" DC1_SDDM_CONF_DIR="$tmp/etc/sddm.conf.d" \
		DC1_SESSION_BUS_MIGRATE="$tmp/none" sh "$script"
}

# 1. Provisioned owner: packaged defaults win, owner's User= is kept.
mkdir -p "$tmp/etc/sddm.conf.d"
printf '[General]\nDisplayServer=wayland\n\n[Autologin]\nUser=alice\nSession=plasma-mobile\n' \
	>"$tmp/etc/sddm.conf.d/10-dc1.conf"
packaged >"$tmp/etc/sddm.conf.d/10-dc1.conf.apk-new"
run
c=$tmp/etc/sddm.conf.d/10-dc1.conf
[ ! -e "$c.apk-new" ] || fail "apk-new left behind"
grep -qx 'User=alice' "$c" || fail "owner User= lost"
grep -qx 'New=1' "$c" || fail "packaged defaults not applied"
[ "$(ls "$tmp/etc/sddm.conf.d")" = 10-dc1.conf ] || fail "extra files in sddm.conf.d"

# 2. No apk-new: nothing changes.
cp "$c" "$tmp/before"
run
cmp -s "$c" "$tmp/before" || fail "file changed without apk-new"

# 3. Unusable owner value: take the packaged file.
printf '[Autologin]\nUser=bad/name\n' >"$c"
packaged >"$c.apk-new"
run
grep -qx 'User=dc1' "$c" || fail "invalid owner value not replaced"
[ ! -e "$c.apk-new" ] || fail "apk-new left behind (invalid owner)"

echo "dc1-desktop sddm merge: ok"
