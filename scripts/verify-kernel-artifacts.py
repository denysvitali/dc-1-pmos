#!/usr/bin/env python3
"""Verify kernel and optional DTB parity across the APK, rootfs and boot images."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from typing import NoReturn


def fail(message: str) -> NoReturn:
    raise SystemExit(f"kernel artifact parity failed: {message}")


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def apk_file(path: Path, name: str) -> bytes:
    try:
        with tarfile.open(path, "r:*") as apk:
            info = apk.getmember(name)
            if not info.isfile():
                fail(f"{path}: {name} is not a regular file")
            member = apk.extractfile(info)
            return member.read()
    except (OSError, tarfile.TarError, KeyError) as exc:
        fail(f"{path}: cannot extract {name}: {exc}")


def expected_dtb(apk: Path, exported: Path) -> bytes:
    board = "boot/dtbs/mediatek/mt8781-daylight-jagar.dtb"
    if apk_file(apk, board) != exported.read_bytes():
        fail(f"{apk.name} {board} differs from {exported}")
    # pack.sh reserves space for LK's bootargs and initrd on a working copy.
    prepare = Path(__file__).resolve().parents[1] / "boot/dtbswap/prepare-dtb.sh"
    with tempfile.TemporaryDirectory() as tmp:
        padded = Path(tmp) / "padded.dtb"
        if subprocess.run(["sh", prepare, exported, padded]).returncode:
            fail(f"{exported}: cannot prepare dtbswap device tree")
        return padded.read_bytes()


def gunzip(label: str, data: bytes) -> bytes:
    try:
        return gzip.decompress(data)
    except (OSError, EOFError) as exc:
        fail(f"{label}: invalid gzip stream: {exc}")


def boot_payload(path: Path) -> tuple[bytes, bytes]:
    data = path.read_bytes()
    if len(data) < 4096 or data[:8] != b"ANDROID!":
        fail(f"{path}: not an Android boot image")
    kernel_size = struct.unpack_from("<I", data, 8)[0]
    if kernel_size <= 0 or 4096 + kernel_size > len(data):
        fail(f"{path}: invalid kernel size {kernel_size}")
    blob = gunzip(str(path), data[4096 : 4096 + kernel_size])
    if len(blob) < 80 or blob[56:60] != b"ARM\x64":
        fail(f"{path}: kernel slot is not a dtbswap arm64 payload")
    doff, dlen, koff, klen = struct.unpack_from("<4I", blob, 0x40)
    if doff < 80 or dlen < 4 or doff + dlen > koff or klen <= 0 or doff % 8 or koff % 8:
        fail(f"{path}: invalid dtbswap payload table")
    if blob[doff : doff + 4] != b"\xd0\x0d\xfe\xed":
        fail(f"{path}: no FDT at the dtbswap DTB offset")
    if koff + klen != len(blob):
        fail(f"{path}: dtbswap kernel does not end at payload boundary")
    return blob[doff : doff + dlen], blob[koff : koff + klen]


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dtb", type=Path, help="exported board DTB for full image builds")
    parser.add_argument("apk", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("boots", nargs="+", type=Path)
    args = parser.parse_args(argv[1:])
    apk_path, image_path, boot_paths = args.apk, args.image, args.boots
    apk_gzip = apk_file(apk_path, "boot/vmlinuz")
    exported_gzip = image_path.read_bytes()
    if apk_gzip != exported_gzip:
        fail(
            f"{apk_path.name} boot/vmlinuz differs byte-for-byte from "
            f"{image_path} (apk={sha256(apk_gzip)}, export={sha256(exported_gzip)})"
        )

    expected = gunzip(str(image_path), exported_gzip)
    expected_sha = sha256(expected)
    # Kernel-only local updates preserve the running DTB.
    tree = expected_dtb(apk_path, args.dtb) if args.dtb else None
    for boot_path in boot_paths:
        actual_tree, actual = boot_payload(boot_path)
        if tree is not None and actual_tree != tree:
            fail(f"{boot_path}: embedded DTB differs from the prepared APK/rootfs DTB")
        if actual != expected:
            fail(
                f"{boot_path}: inner kernel {sha256(actual)} differs from "
                f"APK/rootfs kernel {expected_sha}"
            )
    if tree is not None:
        print(f"DTB parity passed: padded DTB sha256={sha256(tree)}")
    print(
        f"kernel artifact parity passed: Image sha256={expected_sha}; "
        f"APK/rootfs + {len(boot_paths)} boot images"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
