#!/bin/sh
# Offline tests for the pre-pivot in-place rootfs swap hook in
# installer/src/system/boot.sh (preserves /home & lost+found).
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
BOOT_SH="$REPO_ROOT/installer/src/system/boot.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

ok=0
fail_count=0
assert_ok() {
	desc=$1
	shift
	if "$@"; then
		echo "  ok: $desc"
		ok=$((ok + 1))
	else
		echo "  FAIL: $desc" >&2
		fail_count=$((fail_count + 1))
	fi
}

# Extract the swap block from boot.sh by substituting /mnt/root with $ROOT
# so we execute the exact production code path against a synthetic rootfs.
run_swap() {
	root_dir=$1
	sed -n '/^if \[ -f \/mnt\/root\/\.dc1-migrate\/ARMED \]; then$/,/^fi$/p' "$BOOT_SH" \
		| sed "s|/mnt/root|$root_dir|g" > "$T/swap_snippet.sh"
	sh -eu -c "
		log() { :; }
		fail() { echo \"FAILED: \$*\" >&2; exit 1; }
		. \"$T/swap_snippet.sh\"
	"
}

echo "== test 1: complete staged rootfs swaps atomically and preserves /home =="
R1="$T/root1"
mkdir -p "$R1/sbin" "$R1/etc" "$R1/usr/bin" "$R1/home/alice" "$R1/lost+found"
printf '#!/bin/sh\necho old\n' > "$R1/sbin/init"
chmod +x "$R1/sbin/init"
echo 'ID=nura' > "$R1/etc/os-release"
echo 'precious-data' > "$R1/home/alice/notes.txt"
ln -s usr/bin "$R1/bin"

STAGE="$R1/.dc1-migrate/new-root"
mkdir -p "$STAGE/sbin" "$STAGE/etc" "$STAGE/usr/bin" "$STAGE/home/dc1"
printf '#!/bin/sh\necho new\n' > "$STAGE/sbin/init"
chmod +x "$STAGE/sbin/init"
echo 'ID=alpine' > "$STAGE/etc/os-release"
echo 'placeholder' > "$STAGE/home/dc1/placeholder"
: > "$R1/.dc1-migrate/ARMED"

run_swap "$R1"

assert_ok "new os-release active at root" grep -qx 'ID=alpine' "$R1/etc/os-release"
assert_ok "old os-release preserved in .dc1-old-os" grep -qx 'ID=nura' "$R1/.dc1-old-os/etc/os-release"
assert_ok "old symlink /bin preserved in .dc1-old-os" test -L "$R1/.dc1-old-os/bin"
assert_ok "/home/alice preserved untouched" grep -qx 'precious-data' "$R1/home/alice/notes.txt"
assert_ok "staged /home/dc1 did not overwrite /home" test ! -e "$R1/home/dc1"
assert_ok "lost+found preserved at root" test -d "$R1/lost+found"
assert_ok "ARMED marker consumed" test ! -e "$R1/.dc1-migrate/ARMED"
assert_ok "COMPLETED marker written" grep -qx 'completed' "$R1/.dc1-migrate/COMPLETED"
assert_ok "tmp mode is 1777" test "$(stat -c %a "$R1/tmp")" = "1777"

echo "== test 2: incomplete staged rootfs is ignored without modifying root =="
R2="$T/root2"
mkdir -p "$R2/sbin" "$R2/etc" "$R2/home/alice" "$R2/.dc1-migrate/new-root"
printf '#!/bin/sh\necho old\n' > "$R2/sbin/init"
chmod +x "$R2/sbin/init"
echo 'ID=nura' > "$R2/etc/os-release"
: > "$R2/.dc1-migrate/ARMED"

run_swap "$R2"

assert_ok "old os-release untouched" grep -qx 'ID=nura' "$R2/etc/os-release"
assert_ok "no .dc1-old-os created" test ! -e "$R2/.dc1-old-os"
assert_ok "stale ARMED marker cleared" test ! -e "$R2/.dc1-migrate/ARMED"

echo "test-system-boot-swap: $ok ok, $fail_count failed"
[ "$fail_count" -eq 0 ]
