# Performance — tuning contract and measurements

What is tuned for boot time, idle cost and compositor smoothness, where each
setting lives, how to check it, and what must not regress. Procedures and
output formats for the measurement tools are in
[`tools/performance/`](../../tools/performance/README.md); open work is in the
[roadmap](../roadmap.md#remaining-features).

## Measured result (2026-12-10)

One tablet, before and after upgrading from kernel `6203b970` (linux-dc1 r1)
to kernel `76fb6baa` (linux-dc1 7.4_rc6-r2) with dc1-base r7, dc1-desktop
r16, dc1-audio r3 and plasma-mobile r105 (KWin 6.8.4). Every change below
landed in the same upgrade, so these numbers do not apportion the gain
between them. Boot figures come from one cold boot on each side.

| Metric | Before | After | Tool and field |
| --- | --- | --- | --- |
| Kernel start to `/init` | 1.81 s | 1.35 s | `boot-timeline.py`, `initramfs_run_init` |
| Kernel start to `sddm` | about 8.7 s | 4.81 s | `boot-timeline.py`, `sddm` |
| Kernel start to first frame on glass | 10.19 s | 9.24 s | `boot-timeline.py`, `first_frame_on_glass` |
| Idle `arch_timer` interrupts | about 2200/s | about 810/s | `idle-sample.py`, `irq ... arch_timer` |
| KWin main-thread CPU per flip | 5.7 ms | 3.3 ms | `frame-pacing.py` (default probe), `kwin_cpu ms_per_flip` |
| Flip rate, late flips (>25 ms) | — | 59.2/s, 0 | `frame-pacing.py`, `flips` |
| GPU probe, 100 ms idle gaps, maximum | 9.4 ms | 5.9 ms | `gpu-frame 60 100` |

"First frame on glass" is the kernel's `MT6789 handoff complete` message;
like every log signal it does not prove a lit panel (see
[display](display.md#ground-truth-for-display-work)). The idle sample on the
new kernel is dominated by Wi-Fi: about 3200 MMC (SDIO) interrupts per
second and the `mt76-sdio-txrx` thread, which the tick change does not touch.

## Settings and frame measurements (2026-12-12)

One DC-1 running linux-dc1 7.4_rc6-r15, dc1-base 2.0.0-r11, dc1-desktop
2.0.0-r21 and KWin 6.8.4 ran the old scripts from `98deede` and the r23
scripts in alternating order. Each row covers 16 warm pairs after warm-up.
The isolated virtual KWin session used GTK's GL renderer, a private session
bus and no system bus. The panel was blank. The [launch probe](../../tools/performance/README.md)
timed the first attached buffer committed to the app's own Wayland
toplevel. A physical tap, compositor presentation, device discovery and
readiness to change a setting are separate measurements.

| Application | Earlier median | r23 median | Earlier maximum | r23 maximum |
| --- | ---: | ---: | ---: | ---: |
| GPU Frequency | 788 ms | 756 ms | 843 ms | 795 ms |
| Frontlight & Warmth | 694 ms | 685 ms | 780 ms | 743 ms |
| Charging Profile | 814 ms | 785 ms | 859 ms | 817 ms |

All three defer device discovery or status reads so the GTK thread can
present the window. Settings that depend on those reads stay disabled
until ready. Frontlight's small difference in this sample does not
establish a repeatable speedup.

Three five-second fullscreen Qt Quick runs in virtual KWin (one layer,
one-second warm-up) each recorded 300 swaps. Intervals were 17 ms median,
18 ms p95 and 20–28 ms maximum, with one interval over 25 ms in total.
These are client swap timings. Physical flips still require a lit panel
test in the normal session.

The offscreen Panfrost probe on Mali-G57 MC2 passed pixel checks in all
nine runs (60 samples per run, three runs per gap). No policy changed.

| Idle gap | p95 completion range | Worst completion |
| --- | ---: | ---: |
| Continuous | 3.97–4.24 ms | 4.95 ms |
| 20 ms | 5.68–5.71 ms | 5.83 ms |
| 100 ms | 7.57–7.92 ms | 10.71 ms |

## Tuning contract

### Kernel

Set in the kernel's `jagar_defconfig`; `aports/linux-dc1/required.config`
fails the build if a setting is dropped.

- **Tickless idle with TEO.** `CONFIG_NO_HZ_IDLE=y` and TEO as the only
  cpuidle governor: an idle CPU no longer takes the 250 Hz tick. `HZ=250` and
  high-resolution timers stay. Check `cat
  /sys/devices/system/cpu/cpuidle/current_governor` (`teo`) and the idle
  `arch_timer` rate. The suspend cycle has not been repeated on this kernel;
  see [suspend](suspend.md#timekeeping-and-desktop-input).
- **Scheduler hints.** `UCLAMP_TASK` and `UCLAMP_TASK_GROUP` back the KWin
  floor and launch boost below; `CPU_FREQ_STAT` exposes per-policy
  `stats/time_in_state`; MGLRU, `ARM64_HW_AFDBM` and the process events
  connector are also required.
- **Asynchronous touchscreen probe.** `ilitek_ts_i2c` probes asynchronously so
  its 1 s reset wait overlaps kernel init (about 0.4 s earlier `/init`). The
  Wacom pen therefore registers first (on 76fb6baa: pen `event3`, touch
  `event4`). Never select an input device by event number; match by name or
  by `ABS_MT_POSITION_X/Y`, as the installer does. See [input](input.md#touchscreen).
- **Early panel console.** `CONFIG_JAGAR_FBCON=y` draws printk into the
  framebuffer LK leaves scanning out, from early boot, and mirrors it into the ramoops console zone. It
  cleans the cache once per text row, about 125 ms less interrupts-off time
  before `/init`. Keep it: it is the only on-panel output for a boot that
  fails before the display driver binds.

### Boot path

OpenRC's default runlevel starts one service at a time (`rc_parallel` is
off), so everything ordered before `display-manager` delays the first frame.

- `bluetooth` and `chronyd` start after the display manager through
  `/etc/rc.conf.d/dc1-boot-order.conf`; `dc1-bluetooth`, `dc1-boot-sync` and
  `dc1-first-boot` declare the same order. `dc1-boot-sync` still runs on
  every boot and can still deploy and arm a slot. `iio-sensor-proxy` stays before the
  display manager because it is D-Bus activatable.
- New images do not enable `hwdrivers`: udev's coldplug already loads every
  module. Upgrades retire it once from `sysinit` and record
  `/var/lib/dc1/hwdrivers-retired`, so an owner's later re-add is kept.
- `dc1-audio` applies its mixer state with one `amixer -s` batch (about 20 ms)
  and verifies it with one read-back; see [audio](audio.md).
- The display gate, GPU and USB gadget waits poll every 0.1 s within their
  existing bounds.
- `dc1-frontlight` lights the panel after KWin's first modeset; see
  [boot-time lighting](display.md#boot-time-lighting).

Do not add a service before `display-manager`, or enable `rc_parallel`,
without a `boot-timeline.py --services` comparison.

### Plasma session

Details and checks are in the [Plasma Mobile guide](../plasma-mobile.md#device-and-installer-changes).

- KWin starts through `/usr/libexec/dc1-uclamp 384`. 384 is the largest floor
  that keeps KWin on the A55s (capacity 525); above about 500 it drifts onto
  the A76s. The helper must fail open.
- `plasma-mobile` patch `0004` boosts homescreen app launches to uclamp.min
  1024 and clears the inherited clamp two seconds after the last launch.
  Every inherited boost must stay time-bounded. For launches outside the
  shell, `dc1-launch-boost` records the original PID and fork time before
  boosting. This allows expiry after a delayed exec without widening the
  cleanup window to include older processes.
- New images run one session bus (user `dbus` in the OpenRC user `boot`
  runlevel); installed systems need the documented `rc-update --user` switch.
- `Hidden=true` autostart overrides (with patch `0003`), `/etc/xdg/kded5rc`
  and `POWERDEVIL_NO_DDCUTIL=1` keep idle services and wakeups out of the
  session.
- GPU: `dc1-gpu-freq` stays the single writer (812 MHz floor, 40 ms poll,
  50 ms runtime autosuspend), and `KWIN_DRM_DEVICES` keeps clients on Panfrost;
  see [display](display.md#gpu).

### Build warning

`scripts/check-qml-aot.py ROOTFS` runs at the end of `build-rootfs.sh` and
warns when Alpine's KDE packages embed QML bytecode that the installed QtQml
rejects (on 2026-12-10, qt6-qtdeclarative 6.12.1: 93 files in 26 packages).
Such QML is compiled from source at every start. The fix is an Alpine
rebuild, so the build only warns.

## Measuring a change

Use the A/B tools in [`tools/performance/`](../../tools/performance/README.md):
compare only runs whose `context` line matches, repeat each side at least
three times interleaved, and keep builds off the tablet meanwhile.

| Question | Tool |
| --- | --- |
| Boot milestones and OpenRC order | `boot-timeline.py --services` |
| Idle CPU, interrupts and wakeups | `idle-sample.py --seconds 30 --wakeups` |
| Compositor cadence, late flips, KWin CPU | `frame-pacing.py --seconds 15` |
| App start to first committed buffer | `app-launch.py --runs 5 APP` |
| GPU throughput and wake latency | `gpu-frame` with 0, 20 and 100 ms gaps |

A boost or floor that improves these numbers costs battery. That cost has not
been measured; see the [roadmap](../roadmap.md#remaining-features).
