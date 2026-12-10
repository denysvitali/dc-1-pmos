#!/bin/sh
# Offline tests for the login start-up boost: dc1-uclamp's -b/-t parsing and
# fail-open behaviour, and the KWin and plasmashell shims choosing the timed
# boost, the plain floor, or no helper at all. No root, device or
# CONFIG_UCLAMP_TASK required: a refused clamp must still run the program.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$HERE/../..
BASE=$ROOT/aports/dc1-base
DESKTOP=$ROOT/aports/dc1-desktop

fail() { echo "startup boost test failed: $*" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

${CC:-cc} -Wall -Wextra -Werror -Os -o "$tmp/dc1-uclamp" "$BASE/dc1-uclamp.c"
helper=$tmp/dc1-uclamp

echo "-- usage advertises the timed boost (the shims probe for it)"
usage=$("$helper" 2>&1) && fail "helper without arguments must fail"
case $usage in *'-b BOOST'*) ;; *) fail "usage lacks -b: $usage" ;; esac

echo "-- every form still runs the program with its arguments"
[ "$("$helper" 384 echo a b)" = "a b" ] || fail "plain floor"
[ "$("$helper" -b 1024 -t 1 384 echo a b)" = "a b" ] || fail "timed boost"
[ "$("$helper" -b x -t 1 384 echo a b)" = "a b" ] || fail "invalid boost"
[ "$("$helper" -b 1024 -t 0 0 echo a)" = "a" ] || fail "zero seconds"
[ "$("$helper" bogus echo a 2>/dev/null)" = "a" ] || fail "invalid floor"
"$helper" -z 1 0 true 2>/dev/null && fail "unknown option accepted"
"$helper" 0 "$tmp/missing" 2>/dev/null && fail "failed exec must fail"

echo "-- the watcher is not a child of the program"
# Read the list with the read builtin: an external cat would be a child
# itself (busybox runs cat in-process, dash and bash fork it).
kids=$("$helper" -b 1024 -t 1 0 sh -c 'sleep 0.2; f=/proc/$$/task/$$/children; k=; [ -r "$f" ] && read -r k <"$f"; echo "$k"')
[ -z "$(printf '%s' "$kids" | tr -d ' ')" ] || fail "program has children: $kids"

# Fake helpers: "new" knows -b, "old" predates it. Both log their arguments
# and run the program after them (MIN PROGRAM, or -b B -t S MIN PROGRAM).
mkfake() {
	cat >"$tmp/$1" <<EOS
#!/bin/sh
if [ \$# -eq 0 ]; then echo "$2" >&2; exit 2; fi
echo "\$*" >"$tmp/helper.log"
while [ "\$1" = -b ] || [ "\$1" = -t ]; do shift 2; done
shift
exec "\$@"
EOS
	chmod +x "$tmp/$1"
}
mkfake new-helper 'usage: dc1-uclamp [-b BOOST -t SECONDS] MIN PROGRAM [ARG...]'
mkfake old-helper 'usage: dc1-uclamp MIN PROGRAM [ARG...]'
printf '#!/bin/sh\necho "$*" >"%s/program.log"\n' "$tmp" >"$tmp/program"
chmod +x "$tmp/program"

# shim SOURCE REAL HELPER ARGS...: run SOURCE with its helper and real
# program replaced; leaves helper.log (if the helper ran) and program.log.
shim() {
	source=$1 real=$2 fake=$3
	shift 3
	sed -e "s#^helper=/usr/libexec/dc1-uclamp\$#helper=$fake#" \
		-e "s#$real#$tmp/program#g" "$source" >"$tmp/shim"
	rm -f "$tmp/helper.log" "$tmp/program.log"
	sh "$tmp/shim" "$@"
}
logged() { cat "$tmp/$1" 2>/dev/null || echo none; }

kwin=$DESKTOP/dc1-kwin-wayland-only
echo "-- KWin shim: timed boost, then the 384 floor; --xwayland dropped"
shim "$kwin" /usr/bin/kwin_wayland_wrapper "$tmp/new-helper" --xwayland --socket wayland-1
[ "$(logged helper.log)" = "-b 1024 -t 10 384 $tmp/program --socket wayland-1" ] ||
	fail "kwin new helper: $(logged helper.log)"
[ "$(logged program.log)" = "--socket wayland-1" ] || fail "kwin args: $(logged program.log)"
shim "$kwin" /usr/bin/kwin_wayland_wrapper "$tmp/old-helper" --xwayland --socket wayland-1
[ "$(logged helper.log)" = "384 $tmp/program --socket wayland-1" ] ||
	fail "kwin old helper: $(logged helper.log)"
shim "$kwin" /usr/bin/kwin_wayland_wrapper "$tmp/missing" --xwayland --socket wayland-1
[ "$(logged helper.log)" = none ] && [ "$(logged program.log)" = "--socket wayland-1" ] ||
	fail "kwin without helper: $(logged program.log)"

shell=$DESKTOP/dc1-plasmashell-boost
echo "-- plasmashell wrapper: timed boost to 0, else plain plasmashell"
shim "$shell" /usr/bin/plasmashell "$tmp/new-helper"
[ "$(logged helper.log)" = "-b 1024 -t 10 0 $tmp/program" ] ||
	fail "shell new helper: $(logged helper.log)"
[ "$(logged program.log)" = "" ] || fail "shell args: $(logged program.log)"
shim "$shell" /usr/bin/plasmashell "$tmp/old-helper"
[ "$(logged helper.log)" = none ] && [ "$(logged program.log)" = "" ] ||
	fail "shell with old helper must start plasmashell directly"
shim "$shell" /usr/bin/plasmashell "$tmp/missing"
[ "$(logged helper.log)" = none ] && [ "$(logged program.log)" = "" ] ||
	fail "shell without helper"

echo "-- the autostart override only changes Exec"
override=$DESKTOP/dc1-plasmashell-autostart.desktop
grep -qx 'Exec=/usr/libexec/dc1/plasmashell-boost' "$override" || fail "override Exec"
grep -qx 'X-KDE-autostart-phase=0' "$override" || fail "override phase"
grep -qx 'OnlyShowIn=KDE;' "$override" || fail "override OnlyShowIn"
grep -q '^Hidden=' "$override" && fail "override must not hide plasmashell"

echo "startup boost tests passed"
