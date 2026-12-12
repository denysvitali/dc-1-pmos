#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# pack.sh STUB DTB KERNEL OUT
#
# Lay out [stub | dtb | kernel], patch the stub's payload table, and gzip the
# result so LK's decompressor accepts it as a kernel. The output goes in the
# kernel slot of an Android boot image; see boot/repack-boot.sh.
#
# The stub can only overwrite properties that already exist in our dtb and are
# big enough to hold LK's values -- it cannot grow the tree with the MMU off.
# That is checked HERE, at build time, so the stub's fail-safe path stays a
# real safety net rather than the normal outcome.
set -eu

STUB=${1:?stub}; DTB=${2:?dtb}; KERNEL=${3:?kernel Image}; OUT=${4:?out}
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
sh "$(dirname "$0")/prepare-dtb.sh" "$DTB" "$WORK/dtb"
DTB="$WORK/dtb"

align8() { echo $(( ($1 + 7) & ~7 )); }
SS=$(wc -c < "$STUB"); DS=$(wc -c < "$DTB"); KS=$(wc -c < "$KERNEL")
DOFF=$(align8 "$SS"); KOFF=$(align8 $((DOFF + DS)))

tmp=$WORK
cp "$STUB" "$tmp/img"
# Pad to each offset, then append.
dd if=/dev/zero bs=1 count=$((DOFF - SS)) >> "$tmp/img" 2>/dev/null
cat "$DTB" >> "$tmp/img"
dd if=/dev/zero bs=1 count=$((KOFF - DOFF - DS)) >> "$tmp/img" 2>/dev/null
cat "$KERNEL" >> "$tmp/img"

# Patch the payload table at 0x40 (4 x LE u32), and image_size at 0x10 so the
# kernel-image header still describes the whole blob.
python3 - "$tmp/img" "$DOFF" "$DS" "$KOFF" "$KS" <<'PY'
import struct, sys
p, doff, dlen, koff, klen = sys.argv[1], *map(int, sys.argv[2:6])
d = bytearray(open(p, 'rb').read())
assert d[56:60] == b'ARM\x64', "stub is not an arm64 Image"
struct.pack_into('<4I', d, 0x40, doff, dlen, koff, klen)
struct.pack_into('<Q', d, 0x10, len(d))          # image_size
open(p, 'wb').write(d)
PY

gzip -9 -n -c "$tmp/img" > "$OUT"
echo "pack: stub=$SS dtb=$DS@$DOFF kernel=$KS@$KOFF raw=$(wc -c < "$tmp/img") gz=$(wc -c < "$OUT")"
