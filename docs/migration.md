# Moving from postmarketOS and GNOME to Alpine and Plasma Mobile

If your Daylight DC-1 runs the old postmarketOS (pmOS) build with GNOME
Mobile and systemd, you can stay on the legacy `latest` channel. The new
`alpine-latest` builds use vanilla Alpine Linux, OpenRC and
[Plasma Mobile](plasma-mobile.md). The switch is optional.

> [!CAUTION]
> This is a clean install. **It erases the existing Linux system and all
> files on `userdata`.** Switching boot slots cannot bring those files back.
> Verify a backup on another computer before rebooting the tablet.

Don't add the Alpine release repository to pmOS. The `dc1-migrate upgrade`
command refuses legacy installs. If you're already on vanilla Alpine, follow
[Upgrading](installation.md#upgrading) instead.

## 1. Decide what to save

You'll need a trusted computer with `fastboot`, a USB-C cable, a way to
transfer files privately in both directions and your Wi-Fi password for
the installer. Read the [installation and recovery limits](installation.md)
before starting.

The [migration helper](../scripts/dc1-migrate.sh) saves one account's
`/home/USERNAME` (including hidden files, excluding `.cache` by default),
NetworkManager profiles, SSH host keys and selected DC-1 settings for
updates, charging mode, automatic sleep and GPU frequency.

Save other users' files and any data outside that home separately. Make a
list of apps to reinstall. You'll set a new login password and hostname
during installation. Restoring GNOME configuration files won't recreate
your GNOME desktop in Plasma.

## 2. Prepare the migration on the pmOS tablet

Close apps that write to your files. In a terminal, download the helper
from the [Alpine release](https://github.com/denysvitali/dc-1-pmos/releases/tag/alpine-latest)
and run it from a private directory. Keep this terminal open.

```sh
work=$(mktemp -d)
curl -fsSL -o "$work/dc1-migrate.sh" \
  https://github.com/denysvitali/dc-1-pmos/releases/download/alpine-latest/dc1-migrate.sh
sudo sh "$work/dc1-migrate.sh" opt-in --output-dir "$work"
```

Type `yes` to prepare the backup and download and verify the installer.
The helper doesn't flash anything. If it can't pick a unique account,
append `--user USERNAME` to the last command. If temporary storage is
tight, create the directory on a larger filesystem with
`work=$(mktemp -d /path/to/storage/dc1.XXXXXX)` instead. Use a location
outside the selected home that supports Unix file permissions.

## 3. Verify the copies on your computer

**Stay in pmOS for this step.** Temporary files may disappear at reboot.
The archive is unencrypted and can contain passwords and private keys.
Keep it on private storage. On the tablet, print the directory and record
the backup checksum.

```sh
echo "$work"
sudo sha256sum "$work/dc1-backup.tar.gz"
```

Copy `dc1-backup.tar.gz`, `installer-boot.img` and `SHA256SUMS` from that
directory to a private directory on the computer. The archive is readable
only by root on the tablet. For example, to copy all three files to
a private directory on a trusted Linux drive, replace the destination
below with its mounted path. Use a filesystem that supports permissions.

```sh
dest=/path/to/private-directory
sudo install -m 600 -o "$(id -u)" "$work/dc1-backup.tar.gz" \
  "$work/installer-boot.img" "$work/SHA256SUMS" "$dest/"
```

Safely eject the drive before moving it to the computer.

On the computer, run these checks from the directory containing the copies.

```sh
sha256sum dc1-backup.tar.gz
tar -tzf dc1-backup.tar.gz
sha256sum --ignore-missing -c SHA256SUMS
```

**Stop unless all three checks pass.**

- The backup digest matches the one you recorded on the tablet.
- The archive lists the files you need under `./home/` and finishes without errors.
- The release check prints `installer-boot.img: OK`. Your personal backup has no
  entry in the release checksums.

## 4. Install Alpine

From pmOS, run `sudo dc1-reboot-fastboot` or use the
[hardware keys](installation.md#step-2--enter-fastboot-mode-and-unlock-the-bootloader).
Check the lock state from the computer as described there. Skip the Android
setup steps and skip unlocking if fastboot reports `yes`.

Follow [steps 3–5](installation.md#step-3--flash-the-installer-to-boot_a)
using the verified installer. Choose **Install from network** and create
your account. Reusing your old username helps apps that remember absolute
paths. Confirm **Erase userdata and install Alpine** only when you're ready
to lose the old installation. If Wi-Fi or touch is unavailable, see the
[Linux host fallback](installation.md#install-from-a-computer-advanced--fallback).

## 5. Restore on the Alpine tablet

After Plasma starts, copy your verified archive back to a private location
outside the destination home. Keep the computer copy. Close apps and
open Konsole. Replace the example path below and compare the checksum
again before running the preview. Only restore your own trusted archive.

```sh
backup=/path/to/dc1-backup.tar.gz
sudo sha256sum "$backup"
sudo dc1-migrate restore "$backup" --dry-run
```

Both preview and restore unpack the entire archive into temporary storage.
If `/tmp` is too small, use `sudo env TMPDIR=/path/to/private-directory`
in place of `sudo` for both restore commands on a larger filesystem.

Check the preview names the right **new** account and lists its home.
To choose the destination explicitly, append `--user USERNAME` to both
restore commands. The restore merges files into that account and can
overwrite matching files, Wi-Fi profiles, SSH host keys and DC-1 settings.

```sh
sudo dc1-migrate restore "$backup"
```

Open a few important files, check Wi-Fi and review your preferences in
[Charging Profile](power.md). A restored automatic sleep marker alone
doesn't start the sleep service. Reinstall the apps you need and keep the
off-device backup until you've checked your data. For future releases,
follow [Alpine updates](installation.md#upgrading).
