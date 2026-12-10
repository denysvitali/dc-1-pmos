#!/bin/sh
# Offline tests for dc1-frontlight: light a still-dark frontlight only after
# the compositor and an enabled DRM connector have both been seen for long
# enough, and never overwrite a brightness someone else already set.
# No root, device or compositor required.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
HELPER="$HERE/../../aports/dc1-base/dc1-frontlight"

fail() { echo "dc1-frontlight test failed: $*" >&2; exit 1; }
[ -r "$HELPER" ] || fail "missing helper: $HELPER"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sys=$tmp/sys
bin=$tmp/bin
mkdir -p "$sys/class/backlight/lcd-backlight" "$sys/class/drm/card1-DSI-1" "$bin"
bl=$sys/class/backlight/lcd-backlight/brightness
enabled=$sys/class/drm/card1-DSI-1/enabled
power=$sys/class/backlight/lcd-backlight/bl_power

# Fake pidof: a compositor "runs" while $tmp/compositor exists. Each call is
# logged so the test can see how many polls happened.
cat >"$bin/pidof" <<EOS
#!/bin/sh
echo poll >>"$tmp/polls"
[ -e "$tmp/compositor" ]
EOS
chmod +x "$bin/pidof"

run_helper() {
	: >"$tmp/polls"
	PATH="$bin:$PATH" DC1_FRONTLIGHT_SYSFS="$sys" DC1_FRONTLIGHT_TICK=0 \
		DC1_FRONTLIGHT_TRIES="${1:-50}" DC1_FRONTLIGHT_COMPOSITOR_TICKS=3 \
		DC1_FRONTLIGHT_PANEL_TICKS=2 sh "$HELPER"
}
polls() { wc -l <"$tmp/polls" | tr -d ' '; }

echo "-- dark panel, compositor up, connector enabled: light it promptly"
printf '0\n' >"$bl"; printf '0\n' >"$power"; printf 'enabled\n' >"$enabled"
touch "$tmp/compositor"
run_helper
[ "$(cat "$bl")" = 10 ] || fail "dark frontlight was not lit"
[ "$(polls)" -eq 3 ] || fail "expected 3 polls before lighting, got $(polls)"
[ "$(cat "$power")" = 0 ] || fail "bl_power was touched"

echo "-- a restored brightness is never overwritten"
printf '187\n' >"$bl"
run_helper
[ "$(cat "$bl")" = 187 ] || fail "restored brightness was overwritten"

echo "-- connector never enabled: wait the full bound, then light a dark panel"
printf '0\n' >"$bl"; printf 'disabled\n' >"$enabled"
run_helper 20
[ "$(polls)" -eq 20 ] || fail "did not wait the full bound ($(polls) polls)"
[ "$(cat "$bl")" = 10 ] || fail "timeout fallback did not light a dark panel"

echo "-- no compositor: the connector alone is not enough"
printf '0\n' >"$bl"; printf 'enabled\n' >"$enabled"; rm -f "$tmp/compositor"
run_helper 15
[ "$(polls)" -eq 15 ] || fail "lit without a compositor ($(polls) polls)"

echo "-- unreadable brightness is left alone"
rm -f "$bl"; touch "$tmp/compositor"
run_helper
[ ! -s "$bl" ] || fail "helper wrote an unreadable brightness file"

echo "dc1-frontlight tests passed"
