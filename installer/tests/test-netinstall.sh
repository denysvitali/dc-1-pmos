#!/bin/sh
# Offline tests for release selection, download checks and boot preflight.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
failn=0
ok()  { pass=$((pass + 1)); echo "  ok: $*"; }
bad() { failn=$((failn + 1)); echo "  FAIL: $*"; }

export DC1_PARTLIB="$HERE/../src/partlib.sh"
export DC1_WRITELIB="$HERE/../src/writelib.sh"
export DC1_RELEASELIB="$HERE/../src/release-tag.sh"
DC1_RELEASE_TAG_FILE="$TMP/release-tag"
unset DC1_URL_BASE DC1_BOOT_DEV
DC1_LIB=1
. "$HERE/../src/netinstall.sh"
# Override the real progress and error handlers after sourcing so rejected
# test images can never write the host's installer status file or /dev/kmsg.
say() { :; }
fail() { echo "fail: $*" >&2; exit 99; }

echo "== release selection =="
# Re-source in subshells: no downloads or device writes in library mode.
selected_url() (
 . "$HERE/../src/netinstall.sh"
 printf '%s\n' "$URL_BASE"
)
[ "$(selected_url)" = 'https://github.com/denysvitali/dc-1-pmos/releases/download/alpine-latest' ] \
 && ok "unstamped installer uses alpine-latest" || bad "default release changed"
for tag in alpine-latest alpine-build-123 dc1-v1.2-rc1 pmos-v3; do
	printf '%s\n' "$tag" > "$TMP/release-tag"
	[ "$(selected_url)" = "https://github.com/denysvitali/dc-1-pmos/releases/download/$tag" ] \
		&& ok "installer selects $tag" || bad "installer ignored $tag"
done
[ "$(DC1_URL_BASE=https://example.invalid/override selected_url)" = 'https://example.invalid/override' ] \
 && ok "explicit URL override preserved" || bad "override lost"
for tag in '' latest build-123 alpine-build-0 alpine-build-3a dc1-v dc1-v1..0 '../wrong'; do
	printf '%s\n' "$tag" > "$TMP/release-tag"
	if selected_url >/dev/null 2>&1; then bad "accepted '$tag'"; else ok "rejected '$tag'"; fi
done
rm "$TMP/release-tag"

echo "== sums_digest =="

SHA_A=1111111111111111111111111111111111111111111111111111111111111111
SHA_B=2222222222222222222222222222222222222222222222222222222222222222

cat > "$TMP/SUMS" <<EOF
$SHA_A  jagar-rootfs.ext4.zst
$SHA_B *jagar-boot.img
EOF

got=$(sums_digest "$TMP/SUMS" jagar-rootfs.ext4.zst) && [ "$got" = "$SHA_A" ] \
	&& ok "plain entry parsed" || bad "plain entry: got '$got'"
got=$(sums_digest "$TMP/SUMS" jagar-boot.img) && [ "$got" = "$SHA_B" ] \
	&& ok "binary-marker entry parsed" || bad "binary-marker entry: got '$got'"
sums_digest "$TMP/SUMS" not-there >/dev/null 2>&1 \
	&& bad "missing entry accepted" || ok "missing entry rejected"

cat > "$TMP/SUMS" <<EOF
$SHA_A  dup.img
$SHA_B  dup.img
EOF
sums_digest "$TMP/SUMS" dup.img >/dev/null 2>&1 \
	&& bad "duplicate entry accepted" || ok "duplicate entry rejected"

cat > "$TMP/SUMS" <<EOF
deadbeef  short.img
XYZ1111111111111111111111111111111111111111111111111111111111111111  bad.img
EOF
sums_digest "$TMP/SUMS" short.img >/dev/null 2>&1 \
	&& bad "short digest accepted" || ok "short digest rejected"
sums_digest "$TMP/SUMS" bad.img >/dev/null 2>&1 \
	&& bad "non-hex digest accepted" || ok "non-hex digest rejected"

echo "== http_date_to_datespec =="

got=$(http_date_to_datespec "Thu, 14 Aug 2026 05:31:58 GMT") \
	&& [ "$got" = "2026-08-14 05:31:58" ] \
	&& ok "RFC1123 date parsed" || bad "RFC1123 date: got '$got'"
got=$(http_date_to_datespec "Mon, 1 Jan 2029 00:00:00 GMT") \
	&& [ "$got" = "2029-01-01 00:00:00" ] \
	&& ok "single-digit day padded" || bad "single-digit day: got '$got'"
http_date_to_datespec "not a date at all" >/dev/null 2>&1 \
	&& bad "garbage date accepted" || ok "garbage date rejected"
http_date_to_datespec "Thu, 14 Aug 20261 05:31:58 GMT" >/dev/null 2>&1 \
	&& bad "5-digit year accepted" || ok "5-digit year rejected"
http_date_to_datespec "Thu, 14 Foo 2026 05:31:58 GMT" >/dev/null 2>&1 \
	&& bad "bad month accepted" || ok "bad month rejected"

echo "== assert_dtbswap =="

TMPDIR=$TMP
export TMPDIR

# Synthetic Android v4 image with a PLAIN gzip'd kernel: what a pre-dtbswap
# or regressed release would look like. Must refuse -- a plain image boots
# LK's signed stock tree, the dependency this check exists to prevent.
mkbootimg() { # OUT KERNEL_SLOT_BYTES
	python3 - "$1" "$2" <<'PY'
import struct, sys
img, kern = sys.argv[1], open(sys.argv[2], 'rb').read()
hdr = bytearray(1584)
hdr[0:8] = b'ANDROID!'
struct.pack_into('<I', hdr, 8, len(kern))
open(img, 'wb').write(hdr + b'\0' * (4096 - 1584) + kern)
PY
}
head -c 12345 /dev/zero | tr '\0' 'K' | gzip -c > "$TMP/plain.gz"
mkbootimg "$TMP/plain.img" "$TMP/plain.gz"
! (assert_dtbswap "$TMP/plain.img") 2>/dev/null \
	&& ok "plain (stock-DT) image refused" || bad "plain image accepted"

# A dtbswap payload: gzip([stub | dtb | kernel]), stub arm64 magic at 56,
# payload table at 0x40, FDT magic at the dtb offset. Must accept.
head -c 12345 /dev/zero | tr '\0' 'K' > "$TMP/raw"
want_sha=$(sha256sum "$TMP/raw" | cut -d' ' -f1)
python3 - "$TMP/dtbswap.img" "$TMP/raw" <<'PY'
import struct, sys, gzip
kern = open(sys.argv[2], 'rb').read()
stub = bytearray(5904)
stub[56:60] = b'ARM\x64'
dtb = b'\xd0\x0d\xfe\xed' + b'D' * 996
doff = len(stub); koff = doff + len(dtb)
struct.pack_into('<4I', stub, 0x40, doff, len(dtb), koff, len(kern))
gz = gzip.compress(bytes(stub) + dtb + kern)
hdr = bytearray(1584)
hdr[0:8] = b'ANDROID!'
struct.pack_into('<I', hdr, 8, len(gz))
open(sys.argv[1], 'wb').write(hdr + b'\0' * (4096 - 1584) + gz)
PY
assert_dtbswap "$TMP/dtbswap.img" \
	&& ok "dtbswap payload accepted" || bad "dtbswap payload refused"

# Bogus kernel size in the header: refuse, never guess.
python3 - "$TMP/bogus.img" <<'PY'
import struct, sys
hdr = bytearray(1584)
hdr[0:8] = b'ANDROID!'
struct.pack_into('<I', hdr, 8, 0x7fffffff)
open(sys.argv[1], 'wb').write(hdr + b'\0' * (4096 - 1584) + b'x' * 4096)
PY
! (assert_dtbswap "$TMP/bogus.img") 2>/dev/null \
	&& ok "implausible kernel size refused" || bad "implausible kernel size accepted"

# Kernel slot that does not decompress: refuse.
python3 - "$TMP/notgz.img" <<'PY'
import struct, sys
hdr = bytearray(1584)
hdr[0:8] = b'ANDROID!'
struct.pack_into('<I', hdr, 8, 100)
open(sys.argv[1], 'wb').write(hdr + b'\0' * (4096 - 1584) + b'N' * 100)
PY
! (assert_dtbswap "$TMP/notgz.img") 2>/dev/null \
	&& ok "non-gzip kernel slot refused" || bad "non-gzip kernel slot accepted"

# A payload table whose kernel does not end exactly at the blob end: refuse
# (koff+klen == len is what makes the table self-consistent).
python3 - "$TMP/badtab.img" <<'PY'
import struct, sys, gzip
kern = open('/dev/null', 'rb').read()
stub = bytearray(5904)
stub[56:60] = b'ARM\x64'
dtb = b'\xd0\x0d\xfe\xed' + b'D' * 996
doff = len(stub); koff = doff + len(dtb)
struct.pack_into('<4I', stub, 0x40, doff, len(dtb), koff, 1)  # klen lies
gz = gzip.compress(bytes(stub) + dtb + kern)
hdr = bytearray(1584)
hdr[0:8] = b'ANDROID!'
struct.pack_into('<I', hdr, 8, len(gz))
open(sys.argv[1], 'wb').write(hdr + b'\0' * (4096 - 1584) + gz)
PY
! (assert_dtbswap "$TMP/badtab.img") 2>/dev/null \
	&& ok "inconsistent payload table refused" || bad "inconsistent payload table accepted"

echo "== boot preflight before userdata =="

# Start immediately after both downloads have passed their digest checks.
# Stop at the very first call to the userdata path, even in the success case.
NET_DIR="$TMP/net"
SYSBLOCK="$TMP/sys"
mkdir -p "$NET_DIR" "$SYSBLOCK"
wr_open_target() { echo open > "$TMP/userdata"; exit 0; }
wr_scrub() { echo scrub > "$TMP/userdata"; exit 1; }
expect_preflight_failure() {
	rm -f "$TMP/userdata"
	if (net_install_verified "$TMP/answers") 2>"$TMP/error" ||
		[ -e "$TMP/userdata" ] || ! grep -qF "$1" "$TMP/error"; then
		bad "$2"
		cat "$TMP/error"
	else
		ok "$2"
	fi
}

cp "$TMP/plain.img" "$NET_DIR/$BOOTIMG_NAME"
expect_preflight_failure "not a dtbswap payload" "plain kernel rejected before userdata"
cp "$TMP/dtbswap.img" "$NET_DIR/$BOOTIMG_NAME"
expect_preflight_failure "cannot resolve boot_a" "absent boot_a rejected before userdata"
for name in dc1fixture1 dc1fixture2; do
	mkdir "$SYSBLOCK/$name"
	echo PARTNAME=boot_a > "$SYSBLOCK/$name/uevent"
	echo 16384 > "$SYSBLOCK/$name/size"
done
expect_preflight_failure "found 2" "duplicate boot_a rejected before userdata"
rm "$SYSBLOCK/dc1fixture2/uevent"
expect_preflight_failure "not a block device" "missing boot_a node rejected before userdata"
truncate -s 8388609 "$NET_DIR/$BOOTIMG_NAME"
expect_preflight_failure "larger than boot_a" "oversized image rejected before userdata"

cp "$TMP/dtbswap.img" "$NET_DIR/$BOOTIMG_NAME"
DC1_BOOT_DEV="$TMP/boot_a"
: > "$DC1_BOOT_DEV"
if (net_install_verified "$TMP/answers") && [ "$(cat "$TMP/userdata")" = open ]; then
	ok "valid image proceeds to userdata"
else
	bad "valid image failed boot preflight"
fi

echo
echo "test-netinstall: $pass ok, $failn failed"
[ "$failn" -eq 0 ]
