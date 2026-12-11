# Local kernel builds on the DC-1

## Build

Run from this repository as your normal user:

```sh
./scripts/kernel-local.sh build
```

This runs `scripts/build-packages.sh` (through sudo) on `work/alpine`, or on
`DC1_KERNEL_WORK` when set, and leaves `linux-dc1` and `linux-dc1-modules`
under `work/alpine/packages/aports/aarch64/`. The build uses a fresh Alpine
edge chroot, the pinned kernel archive checked by
`scripts/prefetch-kernel-distfile.sh`, and the shared ccache. The recipe
builds in `$srcdir/linux`, not a commit-named directory: with debug info
ccache hashes the working directory, so a per-commit path would miss on
every kernel bump. Every one of the eight recipes whose `pkgver-pkgrel` APK
is not already cached is built, not only the kernel. Building never installs a package on the host or
writes a boot slot.

The recipe starts from the source tree's `jagar_defconfig`, enables
`DRM_UDL` and `DRM_GUD` as modules and builds in `DRM_DISPLAY_DP_AUX_CHARDEV`
for [AUX diagnostics](../tools/usb/README.md#displayport-status), then runs
`olddefconfig`.
`aports/linux-dc1/required.config` lists every `=y`/`=m`
setting the port depends on (storage, high-resolution timers, cpuidle and
suspend, USB host and gadget, cgroups, Waydroid, sensors, and the
[performance settings](hw/performance.md#kernel)); the recipe fails if
`olddefconfig` drops one, both before and after `Image.gz modules`. It also
checks O2, no `SLUB_TINY`, compaction, and clang/LLD 20. The packaged
configuration is the `.config.kernel` snapshot taken before the separate
GCC-host DTB pass.

Source changes go to the public kernel repository first. Then update
`_commit` and its checksum in `aports/linux-dc1/APKBUILD`,
`KERNEL_COMMIT` in `scripts/versions.env`, and bump `pkgrel`; editing a
sibling kernel checkout alone does not change the package. An unchanged
package version is deliberately reused.

## Install

Install a kernel through the signed repository: a published release reaches
the tablet with `sudo dc1-migrate upgrade` or the weekly updater, and
`dc1-boot-sync` writes and arms the inactive slot while the running slot stays
the fallback (see [Staying current](installation.md#staying-current)). The
kernel APK, rootfs kernel and boot image must contain the same kernel.

Device-tree and initramfs changes need the full image workflow in
[building](building.md); a kernel-only update preserves the running slot's
dtbswap stub, DTB and ramdisk.

## Legacy local installation (systemd images only)

`./scripts/kernel-local.sh install`, `build-install [--reboot]` and
`scripts/kernel-local-install.py install-release` predate the OpenRC images.
They install a systemd confirmation unit and runtime masks, so on the current
Alpine OpenRC system, which has no `/etc/systemd/system`, they fail before
installing a package or writing a slot, at the latest when writing that unit.
A failure that late leaves a record directory under
`/var/lib/dc1/local-kernel/`. Do not use them until they are ported.

On a systemd image the installer checked that the running slot is selected
and proven, that the installed kernel matches it, that the boot signature
and `dc1-boot-sync` match this repository, that the new build banner differs
from the running one, and that the packaged config satisfies
`required.config`. It backed up both boot images and the previous kernel and
modules APKs under `/var/lib/dc1/local-kernel/`, repacked only the kernel
into the running slot's image, deployed it to the inactive slot with
`dc1-boot-sync --deploy` for one try, and verified the readback and the
unchanged fallback. On the next boot `dc1-local-kernel-confirm.service`
either marked the candidate successful or restored the previous packages and
created `/var/lib/dc1/no-auto-update`. These root-only records may contain
private ramdisk configuration and must never be committed.

### Ambient-light device-tree binding

The pinned kernel source supplies the MN29005 driver, Kconfig entry and
`light-sensor@49` DT node on AP i2c1. The package adds no local sensor driver
or DT patch; `required.config` requires `CONFIG_MN29005=m` after Kconfig
resolves the dependencies. Introducing that node requires a full image with
the updated DTB: a kernel-only update preserves the running DTB and cannot add
the sensor. The compiled DTB must retain AP GPIO132/133 pinctrl and disable
SCP before activation. See [sensor constraints](hw/sensors.md#ambient-light-at-i2c1-0x49).
