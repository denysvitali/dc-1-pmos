# Debugging the DC-1 (installer and installed system)

Two debugging contexts exist, with different toolsets:

- **Installation mode** (the installer initramfs) — the `dc1-debug`
  toolkit described in the first half of this page.
- **The installed system** — the channels, evidence sources, and
  ground-truth measurement rules described in the second half. Read that
  half before trusting any "it booted/it's alive" conclusion on this
  hardware.

The installer initramfs carries a debugging toolkit (`dc1-debug`, part of the
`dc1tools` multi-call binary). Its primary interface is the touchscreen: a
**Debug tools (info / checksums / logs)** entry on the installer's main
menu. The same functions are plain subcommands for the USB shells, which
remain the fallback when the panel is dark.

> **Warning.** The debug tools are strictly read-only on partitions and on
> memory. They never flash anything, never select an A/B slot, and never
> write to `lk`, `dtbo`, `preloader`, `vendor_boot`, or the UFS boot LUNs.
> Their only writes are regular files under `/tmp/debug`, which is a tmpfs:
> everything collected is lost on reboot unless you copy it off the device.

## What the on-screen menu offers

**Device info** — one report with:

- the installer version/commit this image was built from (a git short SHA,
  `-dirty` on an unclean build tree; `unknown` if the build had no git);
- kernel release;
- the active A/B slot (`androidboot.slot_suffix` from the kernel command
  line) and boot reason;
- the partition table as seen by Linux (name, device, size);
- memory and uptime.

The kernel command line is filtered through a whitelist before it is shown:
the device serial number is deliberately never displayed, because debug
screens are exactly what gets photographed for bug reports.

**Partition checksums** — md5 and sha256 of `boot_a`, `boot_b`, `lk`,
`dtbo`, `misc`, and `expdb`, streamed in one read pass per partition.
Partitions above 256 MiB are skipped with a note rather than read, so a
mistyped name cannot turn into an hour-long read of `userdata`. The report
is also saved to `/tmp/debug/partition-hashes.txt`.

**Collect logs** — gathers every log source below into `/tmp/debug` and
shows a per-source summary. Individual sources may fail independently; the
summary says which succeeded.

**LK boot log** — reads the LittleKernel current-boot ring immediately and
pages its last ~60 printable lines on the panel (LK records slot selection
and fallback decisions at the end of the ring). It also saves the full ring
to `/tmp/debug/lk-log.txt` in the same format Collect logs uses, so what you
just read can be fetched over USB without a second trip.

Equivalent shell commands (over the USB network or the debug shell):

```sh
dc1-debug info
dc1-debug hash            # or: dc1-debug hash boot_a misc
dc1-debug logs            # or: dc1-debug logs lk
dc1-debug version
```

## Log sources, and where each one lives

**dmesg** — a snapshot of the kernel log, saved to `/tmp/debug/dmesg.txt`.
Taken non-destructively (the kernel ring is not consumed).

**LK bootloader log** — the LittleKernel current-boot log ring: 256 KiB of
physical RAM at `0x7ffbf000`, read through `/dev/mem` (possible because
`CONFIG_STRICT_DEVMEM` is off and the device tree keeps the region mapped).
Saved as `lk-log.bin` plus a printable-text view `lk-log.txt`; the **LK boot
log** menu entry shows the tail of that text on the panel directly.

This ring is reset before LK falls back to the other slot, so it normally
contains the log of the boot that **succeeded**. To see why a slot *failed*,
use the next source.

**expdb** — the partition where LK persists a failed slot's log. The layout
is undocumented, so the tool saves the first 16 MiB raw (`expdb.bin`) plus a
printable-text view (`expdb.txt`); the interesting lines are usually near the
end of the text view.

**pstore** — the kernel's pstore/ramoops records, if any, copied to
`/tmp/debug/pstore/`. Kernel support is built in with geometry from the LK
command line, and the toolkit mounts pstore itself on first use.

> **Warning.** pstore capture is **unverified on this hardware**. An empty
> pstore result is the expected outcome today and is not by itself evidence
> of a fault.

**Early panel console** — with `CONFIG_JAGAR_FBCON=y` (the default) the kernel
draws its log on the panel from early boot, so a boot that fails before the
display driver binds still shows its last lines on screen. The same text is
mirrored into the ramoops console zone until ramoops takes it over; the pstore
warning above still applies to reading it back.

## Getting the files off the device

The device listens on its USB network at `172.16.42.1`. The image carries
dropbear (SSH) but **no scp and no sftp-server**, so pull files over the
shell:

```sh
# one file:
ssh root@172.16.42.1 cat /tmp/debug/partition-hashes.txt > partition-hashes.txt

# everything, concatenated with separators (the image has no tar/scp):
ssh root@172.16.42.1 'for f in /tmp/debug/*; do echo "===== $f"; cat "$f"; done' \
  > dc1-debug-bundle.txt
```

Without SSH, the raw shell on TCP port 4444 works too (`nc 172.16.42.1
4444`), including for a `cat file > /dev/tty` style copy.

## Sharing a bug report responsibly

Collected files may contain identifiers and internal state:

- The on-screen info view omits the serial number by design; raw files do
  not necessarily.
- Review `dmesg.txt` and `expdb.txt` before posting them publicly.
- Never share anything under `/tmp/wifi` (Wi-Fi credentials and association
  logs), and never share `authorized_keys`, key material, or password
  hashes.

## The installed system

### Channels in, ranked by usefulness

Use **SSH on port 22** with the account configured at installation. Wi-Fi
access is verified; USB is configured at `172.16.42.1`, but host-side ECM/SSH
verification is still pending. Local firewall policy can restrict interfaces.

The installed-system raw TCP/USB root shells and USB kernel-log stream have
been removed. Read logs through authenticated SSH (`dmesg` and, where available, `/var/log/messages`).
Installer-mode channels described above remain separate. The system boot
initramfs offers USB rescue only if boot fails, not on a healthy boot.
See [security.md](security.md) for the exposure boundaries.

### Evidence sources, and their traps

**Kernel logs do not prove the panel is lit.** Short DCS writes complete
host-side without a panel ACK, so the display pipeline can report a
flawless power-on (`production power sequence complete`, `first DSI
frame complete`) while the glass is uniformly white. The only
trustworthy panel-liveness signals are:

- the **TE line on GPIO83**: `gpiomon -c gpiochip0 83` — ~200 edges/2 s
  when the panel TCON runs, 0 when it does not; and
- a **DCS read of `0x0a`**: `0x9c` = booster|sleep-out|normal|display-on.

And a DCS read that times out latches the DSI handoff state machine into
its failed phase, refusing every re-enable until reboot — only probe a
state you are willing to lose. Full record: [hw/display.md](hw/display.md).

**LK's current-boot log** is readable from the installed system because
`CONFIG_STRICT_DEVMEM` is off and the DT keeps the region mapped:

```sh
dd if=/dev/mem bs=4096 skip=$((0x7ffbf000/4096)) count=64 | strings
```

This 256 KiB ring is reset before LK falls back, so it normally holds
the log of the slot that **succeeded**; a failed slot's persisted log is
in `expdb` (raw first ~16 MiB, read the tail of the printable view).
For the boot reason, use the last `BOOT_REASON:` entry only if the fresh
ring contains the LK handoff tail marker after it. For a charging boot,
check `/run/dc1-charging-mode`, `/run/openrc/softlevel` and the
`dc1-charging` syslog tag. The runlevel must be `dc1-charging` before
the monitor acts. See the [boot selection rules](hw/power.md#charging-mode).
Use the LK logs for failed boots. Pstore is unreliable on this port.

**Watch what rotates the kernel ring.** Loud per-second log sources evict
early-boot signatures (driver probes, firmware races) by the next
morning: builds before r48 logged `rtc-s35390a 8-0030: alarm IRQ with
INT2 flag clear; disarmed INT2` about twice per second (~24,000 lines per
long boot, observed 2026-08-26) until kernel `8f0bfe8f8a4c` stopped
registering the unusable alarm IRQ (verified on the 2026-08-28 r48 boot,
and still quiet on r54, 2026-08-29). When a fresh-boot signature matters,
capture `dmesg` immediately after boot. Save any logs privately.

**configfs:** never walk `/sys/kernel/config/usb_gadget/` recursively —
any `rmdir` of a gadget function object wedges in uninterruptible D
state for the rest of the boot, and recursive listings have hung behind
such wedges. Inspect shallow single-level listings only. Record:
[hw/usb.md](hw/usb.md).

### Reboot watchdogs

Network loss must never trigger a reboot. The legacy reachability service
and post-switch-root timer are retired. Keep the hardware watchdog and
pre-switch-root rescue lease separate from network checks. A successful
boot-time recovery of a missed kernel deployment can itself request a
reboot. Check the boot sync records below when investigating a slot change.

## Device flags and units reference

Opt-out flags (create with `touch`; all under `/var/lib/dc1/` unless
noted):

| Flag | Effect when present | Consumed by |
| --- | --- | --- |
| `/var/lib/dc1/no-auto-update` | The weekly `dc1-update` skips its `apk update`/`apk upgrade` and parity report | `dc1-update` |
| `/var/lib/dc1/no-charging-mode` | Always start the normal runlevel on charger insertion | Charging Profile → Headless charging, preserved by `dc1-migrate` |

State files (not opt-outs; do not create by hand):

| Path | Meaning | Written by |
| --- | --- | --- |
| `/var/lib/dc1/first-boot-apps-done` | First-boot app installation finished | `dc1-first-boot` |
| `/var/lib/dc1/crond-enabled` | `crond` was added to the default runlevel once (image build or `dc1-base` upgrade); an owner who removes it keeps it removed | `setup-rootfs-services.sh`, `dc1-base.post-install`/`post-upgrade` |
| `/var/lib/dc1/periodic/<job>.last` | Epoch of the last completed weekly `dc1-update`/`dc1-fstrim`; delete it to run the job at the next full hour | `dc1-periodic` |
| `/var/lib/dc1/hwdrivers-retired` | `dc1-base` upgrade already removed the redundant `hwdrivers` coldplug from `sysinit` once; an owner who re-adds it keeps it | `dc1-base.post-upgrade` |
| `/var/lib/dc1/boot-sync-attempted` | Installed kernel hash tried by boot sync. Prevents an automatic retry loop after fallback | `dc1-boot-sync` |
| `/run/dc1-boot-sync.pending` | A slot switch was requested this boot. Leave it in place until reboot | `dc1-boot-sync` |
| `/var/lib/dc1/update-state` | Last upgrade result and, when verified, the release tag, commit, build number and package comparison. A manual `--check` leaves it alone | `dc1-update` |
| `/var/lib/dc1/battery-charge` | Single-use charge estimate for a clean reboot within ten minutes. Consumed even if stale | `dc1-battery-state` |
| `/var/lib/dc1/last-charging-session` | Last headless charge and exit request, readable by local users. The display field records the DRM helper result only | `dc1-charging-monitor` |
| `/var/lib/dc1/enable-auto-suspend` | Sleep opt-in. Also requires the default runlevel link | `dc1-owner-settings` |

OpenRC services and helpers

| Name | Job |
| --- | --- |
| `crond` + `dc1-periodic` | Hourly check that runs `dc1-update` (`apk upgrade`, convergence parity report) and `dc1-fstrim` once a week, default runlevel only |
| `dc1-boot-sync` | Writes the inactive A/B slot with a new kernel/boot image, read-back verified and guarded by a proven fallback |
| `dc1-usb-gadget` | Owns the UDC; completes the ACM+ECM gadget tree in place |
| `dc1-audio` | Applies and reads back the known-good ALSA mixer state in one batch, before the display manager |
| `dc1-bluetooth` | Dmesg-gated unbind/bind repair for the BT firmware race |
| `dc1-sleep-on-blank` | Opt-in screen-off suspend through elogind ([suspend](hw/suspend.md)) |
| `dc1-screen-backlight` | Mirrors DRM connector DPMS state onto both frontlight `bl_power` files |
| `dc1-display-gate` | Panel power-on sequencing gate at boot |
| `dc1-launch-boost` | OpenRC service: two seconds of uclamp.min 1024 for each freshly exec'd desktop application ([plasma-mobile.md](plasma-mobile.md)) |
| `dc1-rtcsync` | OpenRC service: at boot raises a 2000 clock to the newest of the image build time and `/var/lib/dc1/clock-stamp` (never steps back), then refreshes the stamp every 10 min and checks [both clocks](hw/power.md#rtc) after chrony sync and hourly afterwards |
