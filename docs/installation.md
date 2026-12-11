# Installing Linux on the Daylight DC-1

This guide installs the Daylight DC-1 (`jagar`) system using the artifacts built
by this repository's CI. Read the safety summary once before flashing.

> [!CAUTION]
> **Flashing erases `userdata` (all Android data and apps).** Releases record
> `hardware_verified=false` until an exact published release completes full
> end-to-end hardware acceptance.
>
> | Touched | **Never flash** |
> | --- | --- |
> | `boot_a`, `userdata`, A/B slot metadata in `misc` | `preloader`, `lk`, `dtbo`, `vendor_boot`, UFS boot LUNs |
>
> Both boot images deliver the mainline device tree via the
> [dtbswap stub](../boot/dtbswap/README.md). Leave `vendor_boot` untouched (LK
> ignores its DTB). There is no supported dual-boot or complete factory-restore
> procedure; see [Recovery notes](#recovery-notes).

## Quickstart (recommended: on-device Wi-Fi installer)

You only need a computer for the first fastboot step; everything else happens on
the tablet's touchscreen over Wi-Fi.

### Prerequisites

- A computer with `fastboot` (`android-tools`) and a USB-C cable.
- A WPA Wi-Fi network (for the on-device installer). For offline / USB-only
  installs, see [Install from a computer](#install-from-a-computer-advanced--fallback).
- `installer-boot.img` and `SHA256SUMS` from the
  [Vanilla Alpine release (`alpine-latest`)](https://github.com/denysvitali/dc-1-pmos/releases/tag/alpine-latest).

### Step 1 — Verify the download

```sh
sha256sum --ignore-missing -c SHA256SUMS
```

Confirm `installer-boot.img: OK`. The on-device installer fetches and verifies
`jagar-rootfs.ext4.zst` and `jagar-boot.img` itself.

### Step 2 — Enter fastboot mode and unlock the bootloader

1. **Back up your data from Android** (unlocking and installing both wipe `userdata`).
2. On Android, enable Developer Options (**Settings → About tablet → Build number**
   7 times), then turn on **OEM unlocking** under **System → Developer options**.
3. Reboot into LK fastboot mode using any of these:
   - **Hardware keys:** power off, hold **Power + Volume Up**, then select fastboot.
   - **From Android (USB debugging on):** `adb reboot bootloader`
   - **From an existing DC-1 Linux install:** `sudo dc1-reboot-fastboot`
4. Verify the computer sees the tablet and check the bootloader lock state:

```sh
fastboot devices
fastboot getvar unlocked
```

Use the `fastboot` response, not Android's locked/green boot properties, to
check the bootloader state. If it reports `yes`, skip unlocking.

If it reports `no`, unlock the bootloader (**this erases all user data**),
confirm on the tablet, and return to fastboot:

```sh
fastboot flashing unlock
```

### Step 3 — Flash the installer to `boot_a`

```sh
fastboot flash boot_a installer-boot.img
fastboot set_active a
fastboot reboot
```

The tablet boots into the touchscreen installer menu.

*(Tethered `fastboot boot` is unverified on this LK, so the installer is flashed
to `boot_a` and automatically replaced with `jagar-boot.img` at the end of
installation.)*

### Step 4 — Install from the touchscreen

Tap **Install from network** and follow the prompts:

1. **Wi-Fi:** pick your network (or *Type network name*) and enter the WPA
   passphrase (8–63 characters).
2. **Account:** choose your **username**, **password** (hashed locally;
   cleartext is never stored), **hostname**, and **timezone**.
3. **Install now:** confirm erasing `userdata`. The installer downloads the
   release over TLS, verifies SHA-256 digests in full before committing the
   filesystem, writes and grows `userdata`, applies your account/Wi-Fi settings,
   flashes `jagar-boot.img` to `boot_a`, and reboots into the installed system.

### Step 5 — First boot

The system boots via OpenRC + SDDM (Wayland) directly into **Plasma Mobile 6.8**.
Chromium and Dolphin ship in the image. On first boot, `dc1-first-boot`
installs Konsole, KCalc and KWrite from official Alpine edge in the background.
It waits for NetworkManager to report full connectivity, makes up to four
attempts with increasing back-off, and otherwise tries again on the next boot
until it succeeds. Progress is logged to `/var/log/dc1-first-boot.log`.

Turn the amber frontlight on or off with the **Warm Light** tile in the
quick-settings shade; long-press it, or open **Frontlight & Warmth** from the
app drawer, for brightness and warmth sliders. From a terminal,
`dc1-warmth [0..100|toggle]` reads or sets the warmth in percent.

---

## Install from a computer (advanced / fallback)

Use this path when Wi-Fi or the touch UI is unavailable, or when you want to
stream a local image over USB from a Linux host.

**You need:**
- `installer-boot.img`, `jagar-rootfs.ext4.zst`, `jagar-boot.img`, and
  `dc1-install.sh` from the same release (verify all with `sha256sum --ignore-missing -c SHA256SUMS`).
- Linux host tools: `fastboot`, `zstd`, `nc`, `sha256sum`, `ip`, and one of
  `mkpasswd`, `openssl`, or `busybox` (for local password hashing). Run as root
  or with `sudo` available (macOS is not supported because the script uses `ip(8)`).

With the DC-1 in fastboot mode:

```sh
./dc1-install.sh --rootfs jagar-rootfs.ext4.zst \
                 --installer-boot installer-boot.img \
                 --boot-image jagar-boot.img
```

The script asks for username, password (hashed locally), hostname, timezone,
and optional Wi-Fi credentials, flashes `installer-boot.img` to `boot_a`, brings
up the USB CDC-ECM link (`172.16.42.2/24` → `172.16.42.1`, host MAC
`02:1a:11:00:00:01`), streams the decompressed rootfs + SHA-256 over TCP port
5555, waits for `DC1-INSTALL: OK` and reboot to fastboot, then flashes
`jagar-boot.img` to `boot_a` and reboots.

Useful flags (see `installer/host/dc1-install.sh` for full usage):
- Omit `--installer-boot` if the device is already in installation mode.
- Omit `--boot-image` to stop in fastboot for manual flashing.
- `--answers FILE` supplies non-interactive answers.
- `--skip-provision` writes an unprovisioned recovery/dev image (leaves the
  build-time placeholder account; provision manually before enabling networking).
- `--device-ip` / `--host-ip` override `172.16.42.1` / `172.16.42.2`.

---

## How the flow works

The DC-1 boots via MediaTek LK with A/B slots (`boot_a` / `boot_b`).

- `installer-boot.img` starts the touch UI (`dc1-ask`) on the panel while
  bringing up USB CDC-ECM networking (`172.16.42.1`) and USB serial consoles in
  parallel, so a host can always observe or take over.
- Both install paths write the raw ext4 image (label `jagar-root`) to
  `userdata` and withhold the first MiB (ext4 superblock) until the full-stream
  SHA-256 check passes, so an interrupted or corrupted transfer never leaves a
  mountable rootfs.
- Provisioning runs after the rootfs commits and enables `sshd` only after a
  real password hash replaces the build placeholder. If anything fails partway,
  rerun the installer.

## Watching progress and debugging

- Download and write progress appear on the tablet screen.
- Install logs stream on the first USB serial port (`/dev/ttyACM0` on Linux).
- In installer mode only, a debug shell listens on `172.16.42.1:4444` and the
  second USB serial port.
- The installer menu includes **Debug tools** (read-only device info, partition
  checksums, log collection into `/tmp/debug`; see [docs/debugging.md](debugging.md)).

If USB serial or Ethernet does not appear on the host, check the tablet's
screen before assuming it failed to boot. The touch installer can still
complete installation over Wi-Fi.

If a download or transfer aborts partway, rerun the installer. Wi-Fi
diagnostics remain on-device under `/tmp/wifi` and are not written to the
kernel log.

## Staying current

Installed Vanilla Alpine systems track the rolling release automatically —
reflashing is not needed for normal updates:

- Run `sudo dc1-migrate upgrade` at any time (or let `dc1-update` run
  automatically) to verify repository trust, run `apk update && apk upgrade`,
  and arm any updated `linux-dc1` kernel in the inactive A/B boot slot.
- `crond` (default runlevel) checks hourly and runs `dc1-update` once a week,
  at the first hour the tablet is up after the previous run, so weeks spent
  powered off are caught up. It waits while a battery is discharging below
  30 % and retries hourly while offline; it never reboots. A weekly `fstrim /`
  (`dc1-fstrim`) runs the same way. Output goes to syslog
  (`/var/log/messages`, tags `dc1-update` and `dc1-fstrim`).
- Kernel updates take effect on the next reboot, keeping the previous slot as
  fallback.
- Summaries land in `/var/lib/dc1/update-state`, reporting version parity for
  the twelve DC-1 runtime APKs (`linux-dc1`, `linux-dc1-modules`, `dc1-base`,
  `dc1-audio`, `eudev`, `eudev-libs`, `eudev-openrc`, `eudev-hwids`,
  `plasma-nm`, `plasma-keyboard`, `plasma-mobile`, `dc1-desktop`) against the
  rolling release.
- Opt out of automatic updates with `touch /var/lib/dc1/no-auto-update`.
  `sudo rc-update del crond default` stops all scheduled maintenance and
  stays in effect across upgrades.
- Upgrades keep autologin. Provisioning writes your account into
  `/etc/sddm.conf.d/10-dc1.conf`; `dc1-desktop` merges new packaged defaults
  into that file, keeps your `User=` and removes `10-dc1.conf.apk-new`,
  because SDDM reads every file in that directory. If an upgrade to
  `dc1-desktop` r16 stopped at the greeter, upgrading to r17 or later
  repairs it.

### Migrating from an older postmarketOS install (opt-in)

Existing postmarketOS installs track the legacy `latest` release tag and are
**never automatically migrated** to Vanilla Alpine. To opt in, fetch and run
`dc1-migrate opt-in` on the tablet (it asks for explicit confirmation, writes a
mode-0600 backup archive of your home directory, Wi-Fi profiles, SSH host keys,
and `/var/lib/dc1` preferences, and downloads + verifies `installer-boot.img`
from `alpine-latest` without touching any partition):

```sh
curl -fsSL -o /tmp/dc1-migrate.sh \
  https://github.com/denysvitali/dc-1-pmos/raw/main/scripts/dc1-migrate.sh
sudo sh /tmp/dc1-migrate.sh opt-in
# Copy /tmp/dc1-vanilla-alpine-migration/{dc1-backup.tar.gz,installer-boot.img}
# off the tablet, flash installer-boot.img via fastboot, then on the new install:
sudo dc1-migrate restore /path/to/dc1-backup.tar.gz
```

### Updating an old (pre-August-2026) installation

Pre-key installs (device package `pkgrel < 45`) fail `apk update` with
`UNTRUSTED signature`. Run the repair script on the device as root:

```sh
curl -fsSL -o /tmp/dc1-repair-apk.sh \
  https://github.com/denysvitali/dc-1-pmos/raw/main/installer/host/dc1-repair-apk.sh
sh /tmp/dc1-repair-apk.sh
```

The script fetches `dc1-apk.rsa.pub` from the release, verifies it against
`SHA256SUMS`, refuses to overwrite a differing existing key, ensures the
repository list and Alpine key links are present, and runs `apk update && apk upgrade`.

## The side buttons

The two spare hardware buttons ("Quick Action" and "Back Button") are remapped
via udev hwdb to `XF86Launch1` / `XF86Launch2` so they never collide with app
function keys:

| Button | Location | Key emitted | Default action |
| --- | --- | --- | --- |
| Power | side | `KEY_POWER` | Lock / blank (hold for power menu) |
| Volume up / down | side | `KEY_VOLUMEUP` / `KEY_VOLUMEDOWN` | Volume |
| Quick Action | top left | `XF86Launch1` (`KEY_PROG1`) | Screenshot UI |
| Back Button (Walkie Talkie) | bottom right | `XF86Launch2` (`KEY_PROG2`) | Activities overview |

Both spare buttons are schema defaults and can be rebound in **GNOME Settings →
Keyboard → View and Customize Shortcuts**.

## Charging mode

**Experimental:** plugging USB power into a cleanly powered-off DC-1 boots into
a minimal headless `dc1-charging.target` instead of the desktop. Desktop,
Wi-Fi, Bluetooth, USB networking, and `sshd` stay off; the MT6375 charger runs
its hardware CC/CV profile and USB-PD negotiation in-kernel.

| Action | Behavior |
| --- | --- |
| Plug USB power while cleanly powered off | Boots into charging mode with frontlights off |
| Unplug while in charging mode | Powers off cleanly after ~6 s debounce |
| Short-press Power | Warm-reboots into the normal desktop |
| Long-hold Power (PMIC reset) | Hard-resets into the normal desktop |

Detection reads the bootloader's last `BOOT_REASON:` line from the reserved
LK console ring (charger-insert enters charging mode; watchdog/warm-reboot
forces normal boot) and falls back to the 7-day clean-poweroff marker
(`/var/lib/dc1/poweroff-clean`) when unreadable. First-boot provisioning must
have completed (`/var/lib/dc1/first-boot-apps-done`) so a fresh install always
boots to the desktop.

Opt out in **Settings → Charging Profile** or with:

```sh
touch /var/lib/dc1/no-charging-mode
```

Diagnose with `journalctl -t dc1-charging`. See [docs/power.md](power.md) and
[docs/hw/power.md](hw/power.md) for current limits, battery percentage caveats,
and remaining panel power-off verification.

## Recovery notes

- **Never flash `preloader`, `lk`, `dtbo`, or UFS boot LUNs.** The
  authenticated preloader does not accept arbitrary download agents over USB;
  damaging partitions LK depends on can permanently brick the unit without
  vendor-signed recovery files (see
  [preloader-recovery.md](preloader-recovery.md)). The installer resolves its
  targets strictly by GPT name (`userdata` and `boot_a`).
- **Never write `dtbo` or `vendor_boot`.** LK authenticates `dtbo` and builds
  the stock DT from signed `lk_main_dtb` + `dtbo`, ignoring `vendor_boot`'s
  DTB. Both `installer-boot.img` and `jagar-boot.img` deliver the mainline DT
  through `boot/dtbswap` without touching any signed partition.
- **Returning to fastboot from Linux:** always use `sudo dc1-reboot-fastboot`.
  It writes `3` to the surviving watchdog boot-mode nibble (`0x10007024`) and
  clears any stale BCB command in `misc`. Do **not** write `boot-fastboot` to
  the `misc` BCB — this LK treats both `boot-recovery` and `boot-fastboot` as
  recovery before checking the nibble or Volume-Up menu.
- **A/B fallback:** initial installation uses `boot_a`; kernel updates write
  the inactive slot and retain the previous slot as fallback via LK A/B
  metadata.
- **Offline operation:** network loss never triggers an automatic reboot.
