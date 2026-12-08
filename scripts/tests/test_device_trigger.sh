#!/bin/sh
# Verify that device-daylight-jagar.trigger dispatches kernel paths (and
# no-arg invocations) to dc1-boot-sync --deploy while ignoring unrelated paths.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
overlay="$here/../../pmaports/device/testing/device-daylight-jagar"
trigger="$overlay/device-daylight-jagar.trigger"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "device trigger test failed: $*" >&2; exit 1; }

[ -x "$trigger" ] || fail "trigger is not executable"

mkdir -p "$tmp/libexec"
printf '#!/bin/sh\necho boot-sync "$@" >>"%s/boot.log"\n' "$tmp" \
	>"$tmp/libexec/dc1-boot-sync"
chmod 0755 "$tmp/libexec/dc1-boot-sync"

run_trigger() {
	rm -f "$tmp/boot.log"
	DC1_LIBEXEC="$tmp/libexec" sh "$trigger" "$@" ||
		fail "trigger exited non-zero for: $*"
}

run_trigger /usr/share/misc/unrelated
[ -f "$tmp/boot.log" ] && fail "unrelated path deployed a kernel"

run_trigger /boot/vmlinuz
[ -f "$tmp/boot.log" ] || fail "kernel trigger did not run dc1-boot-sync"
grep -qx 'boot-sync --deploy' "$tmp/boot.log" ||
	fail "unexpected dc1-boot-sync arguments: $(cat "$tmp/boot.log")"

run_trigger /usr/share/kernel/postmarketos-mediatek-mt6789/kernel.release
[ -f "$tmp/boot.log" ] || fail "kernel metadata trigger did not run dc1-boot-sync"

run_trigger
[ -f "$tmp/boot.log" ] || fail "no-arg trigger did not run dc1-boot-sync"

echo "device trigger tests passed"
