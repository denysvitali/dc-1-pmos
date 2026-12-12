# Suspend/resume

Current constraints and measurements for the *Suspend/sleep* row in
[README.md](../../README.md#hardware-support-at-a-glance). User policy is in the
[power guide](../power.md); remaining acceptance is in the
[roadmap](../roadmap.md#remaining-features).

## Current status

The MT6358 RTC woke an Alpine system running elogind and Plasma Mobile
twice on `linux-dc1` 7.4_rc6-r15. Both [timed tests](#alpine-timed-wake-2026-12-12)
failed the overall resume check because Wi-Fi returned `-EIO` before
recovering automatically. The [r16 Wi-Fi change](wireless.md#sdio-resume),
physical display, touch and power-key wake still need hardware checks.

Only `[s2idle]` is exposed in `/sys/power/mem_sleep`; hardware `deep` suspend
is unavailable. Battery-current savings have not been measured. Automatic
sleep remains opt-in. Fresh installs disable PowerDevil's idle suspend in
every profile and leave the OpenRC sleep watcher out of the default runlevel.

### Alpine preflight (2026-12-12)

The tablet ran `linux-dc1` 7.4_rc6-r15. Upgrading `dc1-base` from
2.0.0-r11 to 2.0.0-r14 and `dc1-desktop` from 2.0.0-r21 to 2.0.0-r24
brought all twelve installed runtime packages into line with
[build 519](https://github.com/denysvitali/dc-1-pmos/releases/tag/alpine-build-519).
The active boot image still matched [build 515](https://github.com/denysvitali/dc-1-pmos/releases/tag/alpine-build-515)
by SHA-256.
The kernel, DTB and stub matched 519. Only `bin/dc1tools` differed among
the ramdisk files. This was an in-place upgrade with no reboot.

Preflight initially refused the PMIC clock skew. After the
[clock service corrected it](power.md#rtc), preflight passed.
`--awake-alarm 20` observed exactly one MT6358 RTC interrupt after
19.446 seconds. The RTC uses whole-second deadlines. The alarm disarmed
itself, both elapsed clocks read 20.448 seconds after the duplicate check,
and all suspend counters stayed unchanged.

With the screen off and the tablet awake on battery, the gauge recorded
6,463 µAh over 120.01 seconds (193.9 mA average). Three earlier two-minute
samples before the upgrade averaged 189.5, 189.9 and 191.2 mA. These
unpaired samples cannot establish an upgrade effect or suspend savings.

### Alpine timed wake (2026-12-12)

On the same upgraded tablet, the active boot image matched build 515
(`jagar-boot.img` SHA-256
`7b3924bbe4b42cc36775a36d58ef18b81bb8c68292b7386173f7aee637e51d4c`).
All twelve runtime versions matched build 520. A second awake check
delivered one interrupt after 19.702 seconds and disarmed. With external
power connected, the USB gadget bound and automatic sleep off,
`--suspend 30` requested one s2idle cycle through elogind.

| Observation | Result |
| --- | --- |
| Elapsed boottime / monotonic time | 33.142 s / 5.181 s, giving 27.961 s asleep |
| Wake | One RTC interrupt, wake IRQ 151 matching the PMIC parent, alarm cleared |
| Kernel counter changes | `success` +1, `fail` +0, `failed_resume` +1, early and noirq resume errors unchanged |
| Session | elogind, NetworkManager, SDDM, KWin and plasmashell retained their PIDs |
| Wi-Fi | [MT7902 driver error](wireless.md#sdio-resume), automatic reassociation and successful HTTPS over `wlan0` |

The second supervised cycle used the same boot image and kernel, with
all twelve runtime versions matching build 522. The awake alarm fired
once after 19.956 s and cleared. With `--suspend 30 --trace-wifi`, the
tablet slept for 28.904 s. One PMIC interrupt woke it on IRQ 151 and
the alarm cleared. The kernel again recorded one success and one
`failed_resume`. The desktop and service PIDs were unchanged. Wi-Fi
carrier was down at resume and back eight seconds later. The
[SDIO trace](wireless.md#sdio-resume) isolated a mailbox timeout.

The display was blank before both tests. It still reported `Off` after
the first. After the second, DRM reported `On` and the frontlight
reported `bl_power=0`. Software state alone cannot establish redraw,
unlock or touch response. Both wakes were timed and externally powered.
Power-key wake and battery savings require separate tests.

### Repeating the test

Run the [preflight and timed comparison](../../tools/power/README.md#timed-suspend-and-battery-comparison)
with local recovery. Start with `--awake-alarm 20` and verify that the
PMIC delivers exactly one interrupt and disarms while the tablet stays
awake. Then check a short externally powered suspend cycle. The
paired test uses the same duration awake and suspended on battery, checks
kernel counters, the PMIC wake IRQ, process continuity and Wi-Fi carrier.
Also check traffic, the physical display and touch.

## Display restoration

Display-domain power loss reset two parts of the active DMA path:

- LARB0/1 port `MMU_EN` bits changed from zero to one although the DT has no
  enabled IOMMU and OVL submits physical addresses. Kernel `110d34e0792a`
  links physical-DMA overlays to their SMI suppliers and restores MMU bypass
  with checked readback. Active OVL0 holds LARB0 and SMI common; OVL2L/LARB1
  remain suspended because they are unused in the production path.
- OVL request limits, urgent requests and buffer thresholds reverted to
  reset values. The output-clamp bit also cleared. Kernel `2e706d50b9c8`
  caches this policy only after a successful first-frame check, then restores
  it with checked readback before later pipeline starts.

The observed request limits changed from `0xf1ff5555` to `0x41ffbbbb`, urgent
requests from `0x5555` to `0x20305555`, low thresholds from zero to `0x30020`,
and high thresholds from `0x80000000` to `0x40000`. FIFO controls and
second-stage GMC settings did not change. The fixes preserve the translated
DMA path and all first-frame underflow/quarantine checks. These are
kernel-only updates; the running DT, dtbswap stub and initramfs are preserved.

## Timekeeping and desktop input

A previous 20-minute r63 cycle woke with the power key and restored the image,
but journald's three-minute watchdog expired and logind restarted. GNOME lost
its input descriptors and could not reopen them until GDM was restarted at
the greeter. The touchscreen controller was still delivering valid events.
Restarting GDM in a logged-in session would discard that session.

With `CONFIG_CPU_IDLE` unset, `cpuidle_idle_call()` used `default_idle_call()`
before the s2idle path that freezes the tick. `CLOCK_MONOTONIC` continued
through sleep while userspace was frozen. Systemd 262's
[service watchdog uses CLOCK_MONOTONIC](https://github.com/systemd/systemd/blob/v262/src/core/service.c).

The board-gated `jagar_wfi` driver now registers architectural
`cpu_do_idle()` WFI on all eight CPUs, preserving interrupt masking. Its
second state, `WFI-S2`, supplies `enter_s2idle` so the cpuidle core can freeze
the tick and timekeeping; state zero is excluded from s2idle selection.
The kernel recipe's `required.config` requires `CONFIG_CPU_IDLE=y` and
`CONFIG_ARM_JAGAR_CPUIDLE=y`. No new PSCI state or device-tree change is
needed. High-resolution timers and service watchdogs are retained.

The kernel is tickless when idle (`CONFIG_NO_HZ_IDLE=y`, with TEO as the only
cpuidle governor), so an idle CPU no longer takes the 250 Hz tick. Neither WFI
state stops the local arch timer, so no broadcast timer is involved; the
s2idle path (`enter_s2idle` and `tick_freeze()`) does not depend on the tick
mode or the governor. A deeper PSCI idle state added later must declare
`local-timer-stop`. The [timed wake](#alpine-timed-wake-2026-12-12) ran on
this tickless kernel. A clean resume and the owner opt-in cycle remain
unverified.

## PostmarketOS validation (2026-10-02)

The r65 kernel and matching modules were built natively with LLVM 20. The
packaged config includes the WFI driver and `CONFIG_RTC_DRV_MT6397=m`.
Installation verified kernel/package parity and the complete 64 MiB inactive
slot readback. The candidate boot confirmed slot a, keeping the successful
r64 slot b as fallback. These are local-development results; they do not
qualify an exact published release artifact set.

With USB power connected and the panel on at 60 Hz, automatic-return tests
passed `devices` once and `platform` three times. Return times were
11.15–11.26 seconds. All four preserved active LARB0 physical routing, all
ten OVL request/buffer policy registers and the output-clamp bit. First-frame
status was `0x4003`, with no underflow or quarantine, and TE was 59.18 Hz.

The PMIC RTC registered automatically as `rtc1`, while the built-in S35390A
remained `rtc0` and the boot-time clock source. The PMIC clock was synchronized
to the system clock before testing. A 20-second awake alarm produced one RTC
alarm interrupt (`RTC_AF`) and disarmed correctly. Then a one-shot helper
armed and read back each alarm, temporarily lifted the sleep masks and
requested `systemctl suspend`:

| Alarm delay | Recorded sleep | Monotonic elapsed | Boottime elapsed |
| --- | --- | --- | --- |
| 30 s | 26.608 s | 15.455 s | 42.063 s |
| 240 s | 237.205 s | 15.639 s | 252.844 s |

Elapsed values include suspend preparation, device resume and an eight-second
post-resume observation. Sleep is the increase in `CLOCK_BOOTTIME` minus the
increase in `CLOCK_MONOTONIC`. Kernel printk timestamps therefore no longer
measure the time asleep.

Both cycles received exactly one RTC alarm interrupt and logged wake from
MT6358 parent IRQ 152. Power-key IRQ counts did not change. Every CPU's
`WFI-S2` s2idle usage counter increased. Logind, journald and GDM retained
their PIDs with zero restarts; GNOME retained the same process and all five
input-device descriptors. No display quarantine or first-frame failure was
logged; first-frame status was `0x4003`. After the long cycle, TE was 59.18 Hz
and OVL policy/physical LARB0 routing still matched the stage-test baseline.
These checks establish service/input access and display-path restoration;
human relight, redraw and touch checks remain necessary.

The known mt7921s resume `-EIO` occurred in each test; NetworkManager was
connected after both real cycles. Final `suspend_stats` showed success=6,
fail=0 and failed_resume=6, including the four debug cycles. Alarms were
cleared, the sleep masks restored, PM diagnostics restored to zero and the
boot-time test service/timer removed. The automatic-sleep marker was never
created.

## Test and recovery constraints

For s2idle, automatic-return `pm_test` supports `freezer`, `devices` and
`platform`. The kernel rejects `processors` and `core` with `-EAGAIN` before
testing them. Device tests can break display resume even though they return
without a wake event; establish local recovery before using them.

Keep configfs gadget objects bound. Removing gadget functions can wedge tasks
in D state and prevent freezing. A freezer-only pass does not prove device
resume or a wake path.

The external S35390A supplies timekeeping only; its unusable board alarm IRQ
stays disabled. The packaged PMIC RTC supplies the verified timed wake path;
see the [RTC reference](power.md#rtc). Before another timed test, identify the
PMIC RTC, check its clock and wake-enable state, refuse an existing alarm,
and verify the new alarm's readback. Clear the alarm and restore the original
sleep policy after the test. Do not rely on an RTC number without checking
its name. USB gadget and hall-switch wake remain unqualified.

The PMIC power key woke r63 from real s2idle. The hardware watchdog is **not**
a timed recovery path: `mtk_wdt_suspend()` stops it until resume.

## Automatic sleep and remaining acceptance

Keep [Automatic sleep](../power.md#automatic-sleep) off until display redraw,
touch and a reliable wake path are verified on the installed build.
Turning it on creates `/var/lib/dc1/enable-auto-suspend`, adds
`dc1-sleep-on-blank` to OpenRC's default runlevel and starts the service.
Restoring a marker alone leaves the service disabled on a fresh install.
Turning it off removes the marker before stopping and disabling the service.

The watcher asks elogind to suspend via `loginctl suspend` after 60 continuous
seconds on battery with all DRM connectors reporting `Off` and all
frontlights powered down. The fuel gauge must confirm discharge, the
kernel must select s2idle and no boot switch may be pending. Unknown
readings cancel the timer. A changed suspend success counter during the
blank period counts as a manual sleep. After that or any automatic
request, including a failed or timed-out one, the watcher waits for a
connector to report `On` before it can make another attempt.

Next confirm physical relight/redraw and touch, verify clean Wi-Fi resume
on r16, then test the owner opt-in screen-off cycle and
measure battery current while asleep. RTC wake and frozen timekeeping do not
establish hardware deep sleep or power savings.
