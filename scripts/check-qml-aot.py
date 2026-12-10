#!/usr/bin/env python3
"""Warn about installed QML ahead-of-time bytecode that QtQml will reject.

qmlcachegen embeds compiled QML units ("qv4cdata" header followed by the
little-endian V4 data-structure version) in plugins and libraries. When
Alpine moves qt6-qtdeclarative to a release with a new data-structure
version without rebuilding the KDE packages, every such unit fails to load
("V4 data structure version mismatch") and its QML is compiled from source
at every start. That is slower but still works, so this check only reports.

Usage: check-qml-aot.py ROOTFS

Reads ROOTFS/lib/apk/db/installed and scans only packages that depend on
so:libQt6Qml.so.6 (plus qt6-qtdeclarative itself), so the scan stays a few
seconds. The expected version is the highest one found in files owned by
qt6-qtdeclarative. Always exits 0 unless ROOTFS has no apk database.
"""
import mmap
import os
import struct
import sys

MAGIC = b"qv4cdata"
REFERENCE_PKG = "qt6-qtdeclarative"


def unit_versions(path):
    """Return the set of V4 data-structure versions embedded in an ELF file."""
    try:
        with open(path, "rb") as fh:
            if fh.read(4) != b"\x7fELF":
                return set()
            fh.seek(0, os.SEEK_END)
            if fh.tell() < 64:
                return set()
            with mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ) as data:
                found = set()
                at = data.find(MAGIC)
                while 0 <= at <= len(data) - 12:
                    version = struct.unpack_from("<I", data, at + 8)[0]
                    # libQt6Qml carries the bare magic as a constant (0).
                    if version:
                        found.add(version)
                    at = data.find(MAGIC, at + 8)
                return found
    except OSError:
        return set()


def qml_packages(db_path):
    """Yield (package, [relative file paths]) for QtQml-dependent packages."""
    pkg, deps, files, directory = None, "", [], ""

    def emit():
        if pkg and (pkg == REFERENCE_PKG or "so:libQt6Qml.so.6" in deps.split()):
            return pkg, files
        return None

    with open(db_path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line:
                item = emit()
                if item:
                    yield item
                pkg, deps, files, directory = None, "", [], ""
            elif line.startswith("P:"):
                pkg = line[2:]
            elif line.startswith("D:"):
                deps = line[2:]
            elif line.startswith("F:"):
                directory = line[2:]
            elif line.startswith("R:"):
                files.append(os.path.join(directory, line[2:]))
    item = emit()
    if item:
        yield item


def main(argv):
    if len(argv) != 2:
        print("usage: check-qml-aot.py ROOTFS", file=sys.stderr)
        return 2
    root = argv[1]
    db_path = os.path.join(root, "lib/apk/db/installed")
    if not os.path.isfile(db_path):
        print(f"check-qml-aot: no apk database at {db_path}", file=sys.stderr)
        return 2

    per_pkg = {}
    for pkg, files in qml_packages(db_path):
        for rel in files:
            path = os.path.join(root, rel)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            versions = unit_versions(path)
            if versions:
                per_pkg.setdefault(pkg, []).append((rel, versions))

    reference = set()
    for _, versions in per_pkg.get(REFERENCE_PKG, []):
        reference |= versions
    if not reference:
        print("check-qml-aot: WARNING: no QML AOT units in "
              f"{REFERENCE_PKG}; cannot tell the expected version")
        return 0
    expected = max(reference)

    stale = {}
    for pkg, entries in sorted(per_pkg.items()):
        for rel, versions in entries:
            if versions != {expected}:
                stale.setdefault(pkg, []).append(rel)
    total = sum(len(v) for v in stale.values())
    if not stale:
        print(f"check-qml-aot: all QML AOT units match V4 version {expected:#x}")
        return 0
    print(f"check-qml-aot: WARNING: {total} file(s) in {len(stale)} package(s) "
          f"carry QML AOT units that are not V4 version {expected:#x}; "
          "QtQml rejects them and compiles that QML from source at every start "
          "(needs an Alpine rebuild of these packages):")
    for pkg, rels in sorted(stale.items()):
        print(f"  {pkg}: {len(rels)} file(s), e.g. /{rels[0]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
