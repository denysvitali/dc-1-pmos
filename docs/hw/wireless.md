# Wi-Fi and Bluetooth — measurement record

Deep-dive for the status-table rows *Wi-Fi* and *Bluetooth* in
[README.md](../../README.md#hardware-support-at-a-glance). Newest facts last.

## Wi-Fi

MT7902 via mainline mt7921s, **on the mainline device tree**, cold-boot
verified 2026-08-19: `mmc1` enumerates the chip at SDR104 at t=2.7 s,
firmware loads from the system initramfs, `wlan0` associates at t=14 s
with the provisioned credentials, and Tailscale comes up. Three fixes got
it there after the dtbswap switch dropped the signed dtbo that used to
enable it: the host node itself (kernel `231fa88`), the MSDC1 pad rails
VCN18/VMC that vendor `vioa/viob-supply` powered and mainline mtk-sd does
not (kernel `0c26bee` — with them off, pads muxed and card powered still
read all-low), and the boot-time firmware race (pmos `0f63c60`, blobs
staged in the initramfs the built-in driver reads at ~2.8 s).

Needs `CONFIG_FW_LOADER_COMPRESS_ZSTD` — linux-firmware ships the three
MT7902 blobs `.zst`-compressed, and without it the loader reports `-2`
for a file that is present, `hardware init failed`, and no `wlan0`.
Carried by the pinned kernel since `ea54394`.

Firmware discipline (repository rule): MT7902 firmware and
`regulatory.db` must come from upstream `linux-firmware` and
`wireless-regdb`, fetched at build time and checked by exact size and
SHA-256. Stock Android blobs can pass the old firmware handshake and
still fail mainline mt76 UNI commands — a same-named stock blob must
never ship.

The five mt76 worker kthreads (`mt76-sdio-txrx`, `-status`, `-net`,
`-sta`, `mt76-tx`) are SCHED_FIFO. With the kernel's RT default of
uclamp.min 1024 they ran on the A76s, and because `mt76-sdio-txrx` sleeps
on each SDIO transfer whose MSDC completion IRQ lands on CPU0, every
transfer sent an IPI to an A76. Measured 2026-12-10 on kernel `76fb6baa`:
about 0.55 big-core function-call IPIs per MSDC IRQ, 1900-2200/s at
near-idle traffic and about 20000/s during a 40 MB download. dc1-base's udev
rule runs `/usr/libexec/dc1-kthread-little mt76-` when `wlan0` appears:
affinity to the A55s and uclamp.min 0, FIFO priority unchanged. That cut
those IPIs to 0-40/s idle and 7-22/s while downloading, with download speed
and gateway RTT unchanged within noise. Check it with
`grep Cpus_allowed_list /proc/$(pgrep -f mt76-sdio-txrx)/status`
(should list the A55s, `0-5`).

Since linux-dc1 r4 the SDIO worker masks and unmasks the card interrupt
(WHLPCR) with CMD52 byte writes (upstream `66a1eb247678`) instead of 4-byte
CMD53s. On the MT7902 it associates and passes traffic normally: on r4,
`sdio_writel` dropped to zero (`sdio_writeb` about 220/s), MSDC IRQs went
from about 1100/s to about 890/s at 15-20 pkt/s, and download speed and
gateway loss were unchanged. If Wi-Fi ever stops passing traffic after
association, revert this patch first.

### SDIO resume

Both [Alpine timed wakes](suspend.md#alpine-timed-wake-2026-12-12) on
`linux-dc1` 7.4_rc6-r15 recorded `driver own failed` and `-EIO` in the
`mt7921s` resume callback for `mmc1:0001:1`. Firmware reloaded and Wi-Fi
reassociated 3.50 s and 3.48 s after suspend exit respectively. HTTPS
requests bound to `wlan0` succeeded after recovery.

The second cycle's [filtered trace](../../tools/power/README.md#tracing-mt7902-resume)
captured one WHLPCR write, three WHLPCR reads and 502 D2HRM3R reads
inside the callback, with no SDIO transfer errors. The
[driver](https://github.com/denysvitali/dc-1-linux-kernel/blob/6a90685f235658dc02ca8e28dbe2fc362ea64014/drivers/net/wireless/mediatek/mt76/mt7921/sdio_mcu.c#L100-L134)
only polls D2HRM3R after WHLPCR returns ownership. The firmware mailbox
acknowledgement timed out. The trace excludes the later reset and cannot
establish why firmware failed to acknowledge.

The MT7902 had both `runtime-pm` and `deep-sleep` off. Despite those
settings, r15 forced radio deep sleep and handed ownership to firmware
on suspend. The [r16 driver](https://github.com/denysvitali/dc-1-linux-kernel/blob/63bba94ad209f17e528bc2db732337b82ec7caf7/drivers/net/wireless/mediatek/mt76/mt7921/sdio.c#L227-L269)
keeps driver ownership for MT7902 in s2idle when both settings are off
and the host supports `MMC_PM_KEEP_POWER`. It still suspends the host
interface, stops workers and requires the host to retain power. The
usual ownership checks remain in place for actual handoffs.

Hardware validation is pending. Check for a successful resume callback,
no ownership polls, no firmware reload, clean kernel counters and working
traffic. Retaining ownership may increase sleep current. Measure it
against a matching screen-off awake interval before enabling automatic
sleep.

## Bluetooth

MT7902, same upstream firmware — but it did **not** work on any real
boot, and an earlier "Works" here was wrong. `btmtksdio` is built in
(`=y`), so it probes as soon as the SDIO function is enumerated,
measured at t=1.75 s: before the root filesystem carrying `/lib/firmware`
exists. `mediatek/BT_RAM_CODE_MT7902_1_1_hdr.bin` comes back `-2`, btmtk
gives up with `Failed to setup 79xx firmware (-2)`, and `hci0` stays
registered but never completes setup. Nothing looks broken —
`/sys/class/bluetooth/hci0` and the rfkill switch are both present —
while `bluetoothctl` answers `No default controller available`. The
Wi-Fi half of the same chip survives the identical race only because
mt7921s retries the load itself; btmtksdio makes one attempt. Confirmed
by hand on 2026-08-17: one unbind/bind of `mmc1:0001:2` completed setup
in 2.75 s and brought the controller up as `Daylight DC-1`. `dc1-bluetooth`
(device pkgrel=34) does exactly that, ordered before bluetoothd.

**Cold-boot verified 2026-08-17** at kernel pkgrel=24 / device pkgrel=38:
the unit entered active 13 s into a boot that reached `graphical.target`
at 17.9 s, and `bluetoothctl show` reports the controller up as
`Daylight DC-1` with no manual intervention.

**Re-measured 2026-08-22 evening:** same auto-recovery this boot (`Failed
to setup 79xx firmware (-2)` at t=3 s, setup completed ≈8 s later via the
service's unbind/bind), rfkill clear, A2DP Source/Sink + AVRCP UUIDs
registered, and WirePlumber's bluez5 monitor loaded with
SBC/LDAC/aptX/AAC codec plugins — the entire local half of an A2DP chain
exists. `/var/lib/bluetooth` is empty (zero pairings ever) and
Pairable/Discoverable default off, so the remaining work is exactly one
session: enable pairable, pair a peer, stream.

**Fix shipped 2026-08-23 (installer + device r65):** the build is intended to
give the race a winning side on new installs — `installer/build.sh` fetches
`BT_RAM_CODE_MT7902_1_1_hdr.bin` from upstream linux-firmware at build
time (exact size + SHA-256 checked, same discipline as the Wi-Fi blobs)
and stages it into the system initramfs at `/lib/firmware/mediatek/`,
mirroring the proven Wi-Fi pattern, so the single t=1.75 s load attempt
finds the blob on the initramfs root instead of failing. `dc1-bluetooth`
and its initd stay installed as the repair path but now exit 0
immediately unless dmesg carries the `Failed to setup 79xx firmware`
signature, so they should never rebind a healthy controller; already-installed
devices (which converge by apk, not reflash) keep being recovered by that
service. Build-level staging is verified; a fresh boot proving the repair path
did not rebind remains pending.

**State re-measured 2026-08-26 (running r37 boot, ~15 h uptime):**
`bluetoothctl show` reports the controller up — `Daylight DC-1`, public
address, Powered yes, A2DP/AVRCP UUIDs present, Pairable/Discoverable off.
The boot-time dmesg signature could not be re-checked on this boot: the
kernel ring had rotated (the then-active `rtc-s35390a` log storm, fixed
and hardware-verified in kernel r48; see [power.md](power.md), consumed
it). Whether this boot used the repair
unbind/bind or won the race outright is therefore unrecorded — the
fresh-boot check stays in [../roadmap.md](../roadmap.md), followed by the
pairing/streaming session that closes the row.

Pending: one boot from a rebuilt installer/boot image confirming setup
completes with no unbind/bind, then pair and stream A2DP.
