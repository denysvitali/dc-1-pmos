# Verification ledger

Fine print behind `hardware_verified`: which subsystem claim was verified
on hardware, at which package version, on which date. The linked record
page holds the measurements. Alpine results identify the installed
`linux-dc1`, `dc1-base` and relevant desktop packages. Older kernel and
device revision pairs refer to `linux-postmarketos-mediatek-mt6789` and
`device-daylight-jagar`. Open tests live in the [roadmap](roadmap.md).

| Claim | Verified at | Date | Record |
| --- | --- | --- | --- |
| dtbswap boots the mainline DT (model string, DRM, GNOME atomic) | pre-pin bring-up | 2026-08-19 | [dtbswap README](../boot/dtbswap/README.md) |
| installer-boot dtbswap reaches installation mode on a stock-DT-affected unit | issue #1 affected-unit build (exact release hash not recorded) | 2026-08-24 | [installation architecture](installation.md#how-the-flow-works) |
| Autonomous OTA cycle (apk → slot write → first-try boot) | linux r31 era | 2026-08-23 | [README.md](../README.md#living-with-it) |
| Display: DPMS off/on relight (`DSI_SW_CTL_EN` fix, TE + DCS ground truth) | linux r37 (`2466a7f6`) | 2026-08-24 | [hw/display.md](hw/display.md) |
| GPU: Panfrost native on mainline DT, devfreq cooling | kernel `981870b`/`0f6e730c92d6` builds | 2026-08-19 / 08-22 | [hw/display.md](hw/display.md) |
| GPU wake latency: high-resolution timers, 100 ms idle-gap p95 8.11–8.20 ms and max 8.37–9.89 ms at 700 MHz; offscreen, not compositor FPS | linux r57 | 2026-09-12 | [hw/display.md](hw/display.md) |
| Chromium WebGPU compatibility: 64 compute values, 16 rendered pixels and canvas completion on Mali/Panfrost; core features unavailable | Chromium `154.0.8037.92-r0`, Mesa `26.2.3-r1`, linux r65 / device r105 with r108 launch flags | 2026-10-03 | [hw/display.md](hw/display.md#chromium-webgpu-compatibility-mode) |
| Frontlight warmth crossfade slider | device r66 | 2026-08-24 | [hw/display.md](hw/display.md) |
| Plasma Mobile session: gdm autologin into KWin/plasmashell, auto-rotation, Plasma Keyboard toggle, orientation bridge stands down; owner reports it works well (additive, GNOME default unchanged) | device r117 candidate on a r116 install (files deployed by hand), plasma-mobile 6.8.1 | 2026-10-25 | [plasma-mobile.md](plasma-mobile.md) |
| Non-root PAM password check (`unix_chkpwd` as the user) returns 0 for the account password once `/etc/tcb` is 0711; returned `user unknown` at 0700 | device r116 + live chmod, musl 1.2.6, linux-pam 1.7.1 | 2026-10-25 | [plasma-mobile.md](plasma-mobile.md) |
| Touchscreen multitouch | earlier bring-up | pre-2026-08-17 | [hw/input.md](hw/input.md) |
| Pen: kernel events (proximity/touch/barrel/eraser/pressure) | linux r31 | 2026-08-23 | [hw/input.md](hw/input.md) |
| Pen: axis resolution, orientation, pressure scale, visible-area map | linux r32–r35 | 2026-08-23 | [hw/input.md](hw/input.md) |
| Pen: edge-alignment fix after `prop.max_*` refit | fix present in linux r38+; r54 running | **pending hands-on alignment pass** | [hw/input.md](hw/input.md) |
| Power key: blank/wake/menu event path | device r64-era gschema | 2026-08-23 | [hw/input.md](hw/input.md) |
| Wi-Fi: cold-boot associate on mainline DT | kernel `231fa88`+`0c26bee` build | 2026-08-19 | [hw/wireless.md](hw/wireless.md) |
| Bluetooth: controller up via repair path | kernel r24 / device r38 | 2026-08-17, re-measured 08-26 | [hw/wireless.md](hw/wireless.md) |
| Bluetooth: race won outright by initramfs staging (no repair) | device r65 boot image | **pending fresh boot** | [hw/wireless.md](hw/wireless.md) |
| Bluetooth: pairing + A2DP streaming | — | **pending session** | [hw/wireless.md](hw/wireless.md) |
| USB gadget: ECM completion + clean bind on real boot | device r34 | 2026-08-22 | [hw/usb.md](hw/usb.md) |
| USB gadget: SSH over ECM from a host | — | **pending host** | [hw/usb.md](hw/usb.md) |
| USB host: charging hub DR_SWAP, enumeration, charging | live UTMI session override equivalent to kernel `a1a5a465fb61` | 2026-08-28 | [hw/usb.md](hw/usb.md) |
| USB host: packaged-kernel hub enumeration in sink-host mode | linux r50 / device r85 | 2026-08-28 | [hw/usb.md](hw/usb.md) |
| USB host: 40B0 charging and internal hub/MCU/Billboard in both Type-C orientations; fresh hub status has no downstream connection, mouse absent | linux r60 / device r102 | 2026-09-22; one reconnect, downstream input remains unverified | [hw/usb.md](hw/usb.md#2026-09-22-lenovo-40b0-attachment-running-kernel-r60--device-r102) |
| USB-PD: 40B0 12 V/3 A contract and accepted dock-initiated data-role swap; Billboard modes not attempted | linux r60 / device r102 | 2026-09-22; downstream USB failure remains unresolved | [hw/usb.md](hw/usb.md#lenovo-return-attachment-pd-and-billboard-checks) |
| USB docking: modular drivers, late PD identity and package parity | linux r61 / device r103 | **offline checks only; dock acceptance pending** | [USB docking](usb-docking.md) |
| USB host: PIO hub status URB survives repeated reconnect | linux r52 (`05abbc2ae75c`) | **patched kernel booted 2026-08-28; physical reconnect pending** | [hw/usb.md](hw/usb.md) |
| USB host: source-host downstream receiver/keyboard enumeration | linux r60 | 2026-09-18; input events and charging-hub sink-host acceptance pending | [hw/usb.md](hw/usb.md) |
| USB host: replacement hub, Logitech receiver hotplug and working mouse; Ethernet and storage driver binding | linux r60 / device r102 | 2026-09-22; mouse use owner-confirmed in source-host mode; Ethernet/storage traffic unverified | [hw/usb.md](hw/usb.md#2026-09-22-replacement-hub-running-kernel-r60--device-r102) |
| USB role: gadget return after host mode | linux r50 / device r85 | **pending PC session** | [hw/usb.md](hw/usb.md) |
| configfs: D-state wedge measurement, teardown removed | device r34 | 2026-08-17 | [hw/usb.md](hw/usb.md) |
| Internal storage: UFS | earlier bring-up | pre-2026-08-17 | [hw/storage.md](hw/storage.md) |
| microSD: SDXC enumeration (`CONFIG_REGULATOR_GPIO`) | linux r31 (`27918e9d5c92`) | 2026-08-23 | [hw/storage.md](hw/storage.md) |
| Fuel gauge: 2× r_fg correction, referee test | kernel r22 (`d8ed2cdfd537`) | 2026-08-21 | [hw/power.md](hw/power.md) |
| Pack gauge: suppress non-answering BQ power supply + thermal zone | linux r50 (`15fd2e78b746`) | 2026-08-28 | [hw/power.md](hw/power.md) |
| Charger: AICR policy flips pack to charging (live i2c A/B) | kernel r21 (`4fde6edeac00`) | 2026-08-21 | [hw/power.md](hw/power.md) |
| Charger: former r23 fast-charge default ~1.8 A | kernel r23 (`6a12a0831485`) | 2026-08-21 | [hw/power.md](hw/power.md) |
| USB-PD: 12 V PDO contract end-to-end | kernel r25 (`5e36dfcd3193`+`55509d09d028`) | 2026-08-22/23 | [hw/power.md](hw/power.md) |
| Charge rate at the 3.15 A ceiling (~40 %/h) | running r2x build | 2026-08-23 | [hw/power.md](hw/power.md) |
| Normal 3.15 A target: ~3.02 A measured through 10 min light activity and 5 min bounded CPU0 load; board ≤37.5 °C, charger junction ≤56 °C | linux r67 / device r105 with local r116 helpers | 2026-10-20; no pack-temperature or all-core-load qualification | [hw/thermal.md](hw/thermal.md#charging-at-the-normal-target) |
| Pack gauge: slow GPIO-I2C temperature/voltage reads NAK at 0x55/0x0b; RT9471 positive control replies; normal controller restored | linux r67 / device r105 | 2026-10-20; gauge restoration remains open | [hw/power.md](hw/power.md) |
| Charger: independent ADC/PMIC current comparison under all-core load; 12 V PD recovers after cable reconnect; RT9471 remains inactive | linux r65 / device r105 | 2026-10-18; neither thermal-regulation isolation nor secondary-charge acceptance | [hw/power.md](hw/power.md) |
| Charging mode: ring mechanism (BOOT_REASON readout) | device r79 | 2026-08-25 | [hw/power.md](hw/power.md) |
| Charging mode: two reason-1 charger boots, positive current, masked desktop/network/update units, unplug poweroff and physical power-key desktop return | linux r67 / local r114 helpers over device r105 | 2026-10-19; 500 mA cap, retained firmware image; full panel power-off and published-set acceptance pending | [hw/power.md](hw/power.md) |
| Suspend: one clean s2idle cycle | pre-pin build | 2026-08-19 | [hw/suspend.md](hw/suspend.md) |
| Suspend: freezer clean under `pm_test freezer` | kernel r24 (`CONFIG_PM_DEBUG`) | 2026-08-17 | [hw/suspend.md](hw/suspend.md) |
| Audio: speakers, L/R, balance | kernel ≤r20 fixes, device r48 | 2026-08-20 | [hw/audio.md](hw/audio.md) |
| Audio: DMIC capture | running r27 | 2026-08-22 | [hw/audio.md](hw/audio.md) |
| Audio: gain-race transaction fix held | device r60 | 2026-08-23 | [hw/audio.md](hw/audio.md) |
| Audio: UCM2 profile adopted ("Internal Speakers") | device r57, verified r76 | 2026-08-25 | [hw/audio.md](hw/audio.md) |
| Audio: idle-gain shadow fix (live = persisted 18,18/12,12) | linux r36 fix, verified on r37 boot | 2026-08-26 | [hw/audio.md](hw/audio.md) |
| Audio: physical `speaker-test` PCM0=DL1 probe | — | **pending permission** | [hw/audio.md](hw/audio.md) |
| Sensors: accelerometer + SensorProxy orientation | kernel r22 nodes | 2026-08-19, re-measured 08-22 | [hw/sensors.md](hw/sensors.md) |
| Desktop runtime: FUSE, uinput/uhid, sysctls, orientation startup, dormant ModemManager | linux r52 / device r87 | 2026-08-28 | [roadmap.md](roadmap.md) |
| Sensors: AP i2c1/GPIO132–133 staging and write-free MN29 ACK probe | linux r42 (`a4b10323d042`) + corrected device r86 source | 2026-08-28 (`0x49` ACK; returned byte varies with the internal pointer) | [hw/sensors.md](hw/sensors.md) |
| Sensors: physical tilt test (all four poses) | — | **never performed** | [hw/sensors.md](hw/sensors.md) |
| Thermal: 13 LVTS hot trips + NTC trips present on hardware | linux r28 (`a2c27ab3bff1`) | 2026-08-23 | [hw/thermal.md](hw/thermal.md) |
| Thermal: DVFS + cooling devices under load | running r27 | 2026-08-22 | [hw/thermal.md](hw/thermal.md) |
| Type-C/PD stack idle enumeration (`port0`, sink caps) | running r37 | 2026-08-26 | [hw/power.md](hw/power.md) |
| Charger sysfs owner levers present | running r37 | 2026-08-26 | [hw/power.md](hw/power.md) |
| usb0 gadget interface set survives boot (no host attached) | running r37/r76 | 2026-08-26 | [hw/usb.md](hw/usb.md) |
| `rtc-s35390a` log storm observed (~24 k lines/boot) | running r37 | 2026-08-26 | [hw/power.md](hw/power.md) |
| `rtc-s35390a` IRQ storm removed; timekeeping retained | linux r48 (`8f0bfe8f8a4c`) | 2026-08-28 | [hw/power.md](hw/power.md) |
| OpenRC synchronized the PMIC after a service restart. One awake RTC alarm fired and disarmed | linux-dc1 7.4_rc6-r15, dc1-base 2.0.0-r14, dc1-desktop 2.0.0-r24, build 515 boot image | 2026-12-12 | [RTC](hw/power.md#rtc) and [awake alarm](hw/suspend.md#alpine-preflight-2026-12-12) |
| PMIC woke Alpine from 27.961 s and 28.904 s of s2idle. Both cycles had one Wi-Fi resume error. Tracing isolated the firmware mailbox timeout on the second | linux-dc1 7.4_rc6-r15, dc1-base 2.0.0-r14, dc1-desktop 2.0.0-r24, build 515 boot image | 2026-12-12 | [Timed wake](hw/suspend.md#alpine-timed-wake-2026-12-12) and [SDIO resume](hw/wireless.md#sdio-resume) |
| r51/r53 log-noise and desktop fixes: signatures absent, features live | linux r54 / device r90 | 2026-08-29 | [roadmap.md](roadmap.md) |

## Owed hardware sessions

One boot or hands-on session each; runbooks live in
[roadmap.md](roadmap.md). The README verdicts reflect the evidence already on
record; each open check and the claim it gates are called out explicitly here.

| Session | What it gates |
| --- | --- |
| Published-release installer → provisioning → first login → first update | The repository-wide `hardware_verified=true` claim and fresh-install desktop delivery |
| Next boot: confirm initramfs binds the observed UDC without failed attempts | Clean system-init USB gadget handoff |
| Charging mode: verify full panel power-off and repeat the enter/exit checks on one exact published artifact set | Firmware image remained visible during the validated local-helper cycle; its result does not cover every published artifact |
| Short/long power-key feel, lock/wake, and menu exercise | Phone-like power-key behavior rather than kernel-event presence alone |
| GNOME logout → Wayland greeter/OSK → login | Session lifecycle and extension/orientation recovery after compositor replacement |
| USB host reaches `ssh <user>@172.16.42.1` over ECM | Host-side USB Ethernet/SSH claim |
| Repeated physical reconnect of an ordinary USB 2.0 hub in host mode; gadget return | USB host: downstream enumeration after the r52 `HCD_DMA` fix; the Lenovo 40B0 dock limitation stays separate |
| Quick Action / Back Button key-event confirmation | Shipped F11/F12-to-Launch1/Launch2 remap |
| Hands-on pen checks: mid-proximity eraser flips and ink-under-nib alignment across the glass | Pen digitizer's last two open checks (r41+ boots long since available) |
| Four-pose accelerometer tilt test | Sensors: orientation sign-off |
| MN29 register protocol identification | Ambient-light/proximity sensor |
| One-time `speaker-test` probe | Audio: physical speaker path (needs explicit permission — the speakers are loud) |
| Bluetooth pairing + A/V streaming session; fresh-boot firmware-race check | Bluetooth verdict |
| Clean `s2idle` resume with no new driver errors, physical display and touch checks, power-key wake and paired battery measurements | Suspend/resume and battery savings |

Record the date and measurements under `docs/hw/` and summarize the
verified claim here. Check versions with `apk list --installed linux-dc1
linux-dc1-modules dc1-base dc1-desktop`. The `uname` build counter does
not track pkgrel. Identify the running boot image separately after a
package upgrade. Remove a roadmap item only when its acceptance criteria
are met.
