# Storage and expansion — measurement record

Deep-dive for the status-table rows *Internal storage* and
*Storage & microSD* in [README.md](../../README.md#hardware-support-at-a-glance).

## Internal storage

UFS (SK hynix H9QT0G6CN6-X146 uMCP: 8 GB LPDDR4X + 128 GB UFS — the
press kit's "128 GB eMMC" line is marketing shorthand; the photographed
package is UFS). ✅ Works; no open items.

## microSD

microSD wired as MSDC0 in the board DTS (card-detect + GPIO157 vqmmc
regulator, pins from measured stock values). Insertion invisibility
root-caused 2026-08-23: the DT's `regulator-gpio` `sdcard-io` rail
(GPIO157 select, 1.8/3.0 V states, vsim2-fed) had no driver because
`CONFIG_REGULATOR_GPIO` was unset in `jagar_defconfig`, so the device
never registered, msdc0 probe deferred forever after acquiring the CD
GPIO, and no mmc host appeared. Fix enabled and pinned (kernel
`27918e9d5c92`, linux pkgrel=31) and **verified on hardware 2026-08-23**:
`sdcard-io` registers, msdc0 comes up as `mmc0`, and an inserted 119 GiB
SDXC card enumerates as `mmcblk0` with its partition table. Closed.

The kernel's `required.config` (storage section) keeps the MMC
block/MediaTek host, pin controller, PMIC and GPIO regulators, partition
parsers, and ext4, VFAT and exFAT filesystems built in. FAT also needs codepage 437 and
ISO-8859-1; exFAT defaults to UTF-8. These character tables were missing
from the pinned base config, which also disabled exFAT. Kernel pkgrel 56
adds them and checks every requirement after `olddefconfig`. No separate
SD-card `.ko` bundle is needed in either initramfs. The package installs
the resolved config under
`/usr/share/kernel/postmarketos-mediatek-mt6789/config` for inspection.

This packaging change has passed Kconfig resolution, not a hardware mount
test. After building and safely booting the matching image, check for
`/sys/class/mmc_host/mmc0` and `/dev/mmcblk*`, identify the partition's
filesystem with `blkid`, then test a read-only mount of that partition.
Card enumeration alone does not verify filesystem support.

Related MSDC fix kept for the pattern: the Wi-Fi half of the board
(MSDC1/MT7902) needed its pad rails VCN18/VMC declared because mainline
mtk-sd never enables the vendor `vioa/viob` supplies — kernel `0c26bee`;
see [wireless.md](wireless.md).

## Rear accessory contacts

Five pogo pads visible in FCC photos, silkscreened `POGO_VUSB_5V`; full
pinout unpublished. Unused by this port. No headset jack (measured).
