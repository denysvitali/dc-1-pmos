#!/usr/bin/env python3
"""Offline regression tests for verify-kernel-artifacts.py."""

import gzip
import io
import os
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "verify-kernel-artifacts.py"
DTB = b"\xd0\x0d\xfe\xed" + b"D" * 12


def make_apk(path: Path, vmlinuz: bytes, dtb: bytes | None = None) -> None:
    files = {"boot/vmlinuz": vmlinuz}
    if dtb is not None:
        files["boot/dtbs/mediatek/mt8781-daylight-jagar.dtb"] = dtb
    with tarfile.open(path, "w:gz") as archive:
        for name, data in files.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))


def make_boot(path: Path, kernel: bytes, dlen: int = len(DTB)) -> None:
    doff = 80
    koff = doff + len(DTB)
    blob = bytearray(koff + len(kernel))
    blob[56:60] = b"ARM\x64"
    struct.pack_into("<4I", blob, 0x40, doff, dlen, koff, len(kernel))
    blob[doff:koff] = DTB
    blob[koff:] = kernel
    write_image(path, gzip.compress(bytes(blob), mtime=0))


def write_image(path: Path, packed: bytes) -> None:
    header = bytearray(4096)
    header[:8] = b"ANDROID!"
    struct.pack_into("<I", header, 8, len(packed))
    path.write_bytes(header + packed)


def run(*args: Path | str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT), *(str(arg) for arg in args)],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    raw = b"kernel-image" * 1024
    image = root / "Image.gz"
    image.write_bytes(gzip.compress(raw, mtime=0))
    apk = root / "linux-test.apk"
    make_apk(apk, image.read_bytes())
    boot_a = root / "installer-boot.img"
    boot_b = root / "jagar-boot.img"
    make_boot(boot_a, raw)
    make_boot(boot_b, raw)

    good = run(apk, image, boot_a, boot_b)
    assert good.returncode == 0, good.stderr
    assert "parity passed" in good.stdout

    make_boot(boot_b, raw + b"drift")
    bad = run(apk, image, boot_a, boot_b)
    assert bad.returncode != 0
    assert "differs" in bad.stderr

    make_boot(boot_b, raw, dlen=len(DTB) + 1)
    bad = run(apk, image, boot_b)
    assert bad.returncode != 0 and "payload table" in bad.stderr

    # Exercise the packer and verifier without a host dtc dependency. Each
    # fdtput leaves its property name in the synthetic tree.
    os.environ["PATH"] = f"{root}:{os.environ['PATH']}"
    (root / "fdtput").write_text('#!/bin/sh\nprintf "%s" "$5" >> "$3"\n')
    (root / "fdtget").write_text('#!/bin/sh\n[ "$2" = /memory ]\n')
    for tool in ("fdtput", "fdtget"):
        (root / tool).chmod(0o755)
    tree = root / "board.dtb"
    tree.write_bytes(DTB)
    stub = root / "stub"
    stub.write_bytes(bytes(56) + b"ARM\x64" + bytes(20))
    kernel = root / "Image"
    kernel.write_bytes(raw)
    payload = root / "payload.gz"
    pack = SCRIPT.parents[1] / "boot/dtbswap/pack.sh"
    subprocess.run(["sh", pack, stub, tree, kernel, payload], check=True)
    blob = gzip.decompress(payload.read_bytes())
    assert DTB + b"bootargslinux,initrd-startlinux,initrd-end" in blob
    assert tree.read_bytes() == DTB
    for boot in (boot_a, boot_b):
        write_image(boot, payload.read_bytes())

    full = ("--dtb", tree, apk, image, boot_a, boot_b)
    bad = run(*full)
    assert bad.returncode != 0 and "cannot extract boot/dtbs/" in bad.stderr
    make_apk(apk, image.read_bytes(), DTB + b"drift")
    bad = run(*full)
    assert bad.returncode != 0 and "differs from" in bad.stderr
    make_apk(apk, image.read_bytes(), DTB)
    good = run(*full)
    assert good.returncode == 0 and "DTB parity passed" in good.stdout, good.stderr
    # Keep the kernel, FDT magic, offsets, and padded length unchanged.
    stale = gzip.compress(blob.replace(DTB, DTB[:-1] + b"X"), mtime=0)
    for boot in (boot_a, boot_b):
        write_image(boot, stale)
        bad = run(*full)
        assert bad.returncode != 0 and f"{boot}: embedded DTB differs" in bad.stderr
        write_image(boot, payload.read_bytes())

print("verify-kernel-artifacts tests passed")
