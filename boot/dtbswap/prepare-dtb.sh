#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Reserve LK handoff properties for both dtbswap packing and release verification.
set -eu

DTB=${1:?input DTB}
OUT=${2:?padded DTB}
die() { echo "pack: $*" >&2; exit 1; }
command -v fdtput >/dev/null && command -v fdtget >/dev/null ||
	die "need fdtput and fdtget (dtc)"

# The stub cannot grow the tree with the MMU off. Pad a copy at build time
# to keep bootloader-specific reservations out of the board DTS.
cp "$DTB" "$OUT"

# bootargs: LK's command line measures ~500 bytes on this device; 1024 is
# generous and costs nothing. The stub NUL-pads whatever slack is left.
fdtput -t s "$OUT" /chosen bootargs "$(printf '%1023s' '')" ||
	die "cannot pad /chosen/bootargs"

# initrd addresses: 4-byte cells, matching what LK writes on this device.
# copy_exact refuses a size mismatch rather than mis-place a big-endian value.
fdtput -t x "$OUT" /chosen linux,initrd-start 0 || die "cannot add linux,initrd-start"
fdtput -t x "$OUT" /chosen linux,initrd-end   0 || die "cannot add linux,initrd-end"

# /memory must already exist -- the stub only overwrites its reg, and a dtb
# with no memory node is a build mistake, not something to paper over.
fdtget "$OUT" /memory reg >/dev/null 2>&1 ||
	fdtget "$OUT" /memory@40000000 reg >/dev/null 2>&1 ||
	die "$DTB has no /memory reg"
