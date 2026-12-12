# Battery, charging, and charging mode — measurement record

Deep-dive for the status-table rows *Battery* and *Charging mode* in
[README.md](../../README.md#hardware-support-at-a-glance). User-facing behavior is summarized in
[../power.md](../power.md); this page is the measurement record. Newest
facts last.

## Fuel gauge (mt6358-fg)

Real current, charge and state of charge, from the MT6366 PMIC's FGADC
coulomb counter (`mt6358-fg`) — it measures pack current through the
sense element and integrates it in hardware. Verified on device
2026-08-16: capacity held at 32% across idle → 8 cores busy → idle while
`current_now` tracked -126 → -245 → -128 mA, and charge integration came
within 1% of the measured current over 60 s (later found circular — see
the 2× correction below — both sides shared the missing factor).
Caveats: the state of charge is initially seeded from open-circuit voltage
and measured against *design* capacity, since nothing here learns a real
full-charge capacity. Kernel support plus `dc1-battery-state` preserve the
measured charge anchor across clean boots no more than ten minutes apart.
OpenRC calls `record` on orderly reboot or poweroff. At startup, `restore`
checks the record before `dc1-rtcsync` advances the software clock floor.
It must remove the record before applying the estimate to `charge_now`.
Stale or corrupt state, hard resets and long power-offs fall back to the
voltage seed. Verify continuity across a clean reboot on the target build.

**The fuel gauge was found to under-report by almost exactly 2×
(2026-08-21, ten-agent investigation + differential referee test):** the
homegrown `mt6358_fg` transcribed MediaTek's FGADC LSBs (381.47
µA/current count, 190.735 µAs/charge count) without the vendor's
per-board correction ×`DEFAULT_R_FG/r_fg_value` — and this board's
factory configuration is a **5 mΩ shunt with a 1.01 charge trim**, proven
from two artifacts on the unit itself: the factory gauge node in
`vendor_boot_a` (`R_FG_VALUE=<5>`, `CAR_TUNE_VALUE=<101>`) and the stock
kernel's own boot log preserved in `expdb` (`r_fg=50 car_tune=1010
DEFAULT_RFG=100`). Stepping the charger's ICHG target 500→900→500 mA gave
dI(chip IBAT)/dI(FG) = **2.02**, and doubling reconciles every earlier
anomaly — idle is really ~267 mA, eight spinning cores ~534 mA, and the
discharge/charge numbers quoted above were all half-truths (the −250 mA
discharge was ~−500 mA; the +233 mA plateau ~+466 mA). Kernel
`d8ed2cdfd537` (pkgrel=22) applies the vendor correction as module
parameters (`mt6358_fg.r_fg_milliohms=5`, `car_tune_permille=1010` —
module params because the signed `lk`/`dtbo` cannot carry DT tuning),
halves the pack-resistance estimate that had absorbed the same factor,
and exposes raw latch counts at
`.../power_supply/mt6358-fg/device/fgc_raw`.
Residuals kept honest: the shunt was never ohmmetered (a constant-ratio
board bypass would look identical remotely; read the marking at next
power-off), and the ~13% gap between chip IBAT and the nominal ICHG
target is unexplained.

## Pack gauge (BQ78Z100) — not answering (P7.1)

The pack's BQ78Z100 — which does learned capacity, persistent SoC and
proper protection — still does not answer: every `bq27xxx-battery` read
of `7-0055` returns `-ENXIO`. The bus is not the problem: the RT9471 at
`0x53` on the same i2c-7 replies, a full scan finds only `0x53`, `0x55`
NAKs both read and write addressing across 60 retries, and the bus
measured 49.2 kHz against 50 kHz requested at the time. The current DT
and the running tree request 400 kHz, so the old NAK result does not
establish behavior at today's bus speed. The vendor 5.10
tree was compared line by line — same bq27xxx glue, same pad tuning
(RSEL_111 1k pull-up, applied and read back in hardware), byte-identical
pinctrl rsel tables, equivalent controller quirks and AC timing — so
nothing in that comparison isolated the failure. `mt6358-fg` stands aside
automatically if the pack gauge ever reports `present=1`. The connector's
SMBus pair, gauge interface mode and electrical path remain candidates;
the NAKs do not establish a broken pack. While it does not answer,
cold/stale boots seed SoC from voltage, learned full-charge capacity is
unavailable, and Linux has no live pack temperature for charge-current
control. Board/SoC critical shutdowns ([thermal.md](thermal.md)) do not
measure cell temperature or establish the factory pack's protection state.
The shipped default is the 3.15 A charger target; Settings → Charging Profile
can reduce it.

A 2026-10-18 charging-side recheck still found no response at either `0x55`
or the alternate `0x0b` on any exposed AP I2C bus. Standard gauge word reads
on i2c7 also failed. This does not establish a connector fault: a controlled
100 kHz session and the electrical path remain to be checked.

On 2026-10-20 (linux r67 / device r105 with local charging helpers), a
controlled slow GPIO-I2C session released only the i2c7 controller, then
selected the known temperature (`0x06`) and voltage (`0x08`) registers at
`0x55` and `0x0b`. All four reads NAKed. A positive control read of RT9471
ID `0x0b` returned `0x69` through the same GPIO path. The tool used 5 µs
minimum sleeps; its actual clock was not measured, so this is not a
100 kHz controller qualification. The controller was rebound, GPIO144/145
returned to I2C function 1, and RT9471 ID and ~3.03 A main-charge current
were verified afterwards. No gauge configuration/manufacturer command or
secondary-charger enable was issued. Further restoration needs electrical
or gauge-interface evidence; keep the BQ node disabled until a real ACK
and plausible protocol readings exist.

Cosmetic suppression landed in kernel `15fd2e78b746` (pkgrel 50): the
production DT keeps the gauge node disabled while it NAKs, so it cannot
register a phantom power_supply, spam `-ENXIO` property warnings, or create
a thermal zone which disables itself. The calibrated `mt6358-fg` fallback
is unchanged. The built DTB reports `status=disabled`, and the r50 boot
verified the result on 2026-08-28: only `mt6358-fg`, `mt6375-charger`, and
`tcpm-source-psy-mt6375-tcpc` registered, all 15 thermal zones were the real
LVTS/NTC zones, and dmesg contained no BQ signature. Re-enable the node only
after a live ACK/protocol measurement.

## Charger and USB-PD (MT6375)

**Charging was found not to work on 2026-08-21** — plugged in at 11%, the
coulomb counter lost ~10.3 mAh over 150 s (−248 mA net) because the
MT6375's input-current limit sat at the bootloader's static 500 mA and
nothing negotiates a higher one: there is no Type-C/PD or BC1.2 driver on
this platform (no `typec`, no extcon), so the charger never learns what
the source can do, the whole input budget feeds VSYS under desktop load,
and the pack subsidises the rest. The driver's `status="Charging"` only
ever meant *charge-enable bit set + VBUS good*, which is why this hid
behind a green-looking sysfs. Verified live over `/dev/i2c-5`: raising
CHG_AICR 500 → 2000 mA flipped the pack from −250 mA to +233 mA
immediately, reproduced across an A/B cycle of the same register, and
pushing to 3000/3175 mA gained nothing more — the ~600 mA input ceiling
observed is the adapter, not the limit. Kernel `4fde6edeac00`
(pkgrel=21) renames the read-only telemetry driver to `mt6375-charger`
and gives it one job beyond telemetry: raise CHG_AICR from the
bootloader's 500 mA to 1.5 A once VBUS appears (one-shot poll; the 4.5 V
MIVR regulation folds back if a weak source sags), plus a writable
`input_current_limit` property for userspace override. Charge enable,
watchdog, interrupts, and constant-charge current/voltage stay untouched
— those are cell-level settings whose normal enforcer (the BQ78Z100)
does not answer here.

**Fast charge then became the default (kernel `6a12a0831485`,
pkgrel=23):** stepping the ICHG target 500→1500→2000→2500 mA on hardware
measured the pack taking 1.46 → 1.8 A while the input pinned at ~1.85 A
with VIN sagging 5.0→4.78 V and the junction at only 34 °C — the wall
adapter, not the device, is the ceiling. The VBUS one-shot policy now
raises the fast-charge target to 2 A alongside the 1.5 A input limit, and
`constant_charge_current` joined `input_current_limit` as writable sysfs,
so the observed ~1.8 A (~22%/h, 0→80% in under 4 h) needs no manual
register writes; a weaker source simply yields less through the MIVR
foldback.

**USB-C PD then came up (kernel `5e36dfcd3193`, pkgrel=24):** the
MT6375's TCPCI bank at i2c-5 `0x4e` (Richtek VID `0x29cf`, PID `0x6375`)
turns out to be a plain TCPCI controller that the bootloader had already
left presenting Rd — which is why PD adapters were applying vSafe5V all
along with nobody home to talk PD to. A new `tcpci_mt6375` driver runs
the generic TCPCI/TCPM stack over it: vendor PHY/timing patch from the
BSP driver, a software-node connector (the signed bootloader DT describes
neither the bank nor an interrupt line) declaring dual power-role support:
sink PDOs of 5 V/3A, 9 V/3A and 12 V/3A plus a deliberately conservative
5 V/500 mA source PDO — everything above stays out because the
charger's OVP buckets top out at 14.5 V — and alert polling instead of
an IRQ (15 ms; since r4, 100 ms while the port is empty and quiet).
Settled contracts flow through TCPM's per-port power supply into the
charger: OVP bucket above the contract voltage, MIVR 800 mV under it,
AICR at the contracted current. First boot of pkgrel=24
verified everything *except* PD: boot chain + slot fallback machinery
clean, charge policy auto-applied at probe, calibrated gauge took the
pack from ~15% to 99% overnight — but `/sys/class/typec` never appeared,
because `CONFIG_USB` had never been set (only `USB_GADGET`), and
`TYPEC_TCPM depends on USB`, so syncconfig silently dropped TCPM, TCPCI,
and the MT6375 driver down the dependency chain. pkgrel=25 sets
`CONFIG_USB=y` (kernel `55509d09d028`; musb becomes dual-role as a side
effect) and is the first build where the Type-C stack actually ships.

**2026-08-22 evening audit (nothing attached):** the stack is alive
end-to-end on the running build — `/sys/class/typec/port0` exists beneath
the bound `mt6375-tcpc` device with `power_role=sink`, `port_type=sink`,
`select_usb_power_delivery=pd0` (PD 3.0), and our declared sink caps read
back as fixed PDOs 5 V/3 A, 9 V/3 A, 12 V/3 A; the charger sits at its
idle policy values (AICR 500 mA) awaiting the VBUS one-shot. Re-measured
idle 2026-08-26: `port0` present, `mt6375-charger` online=0 (on battery),
`mt6358-fg` Discharging, `tcpm-source-psy-mt6375-tcpc` registered.

**Contract formation verified live (2026-08-22/23 night):** with a PD
adapter attached the TCPM settled a contract — pack branch measured
+1.798 A @ 3.998 V with the policy applied (AICR 1500 mA, CCC target
2000 mA) — and the adapter's own display read **11.8 V / 0.82 A**, which
matches the negotiated **12 V PDO** confirmed from the source side
(`tcpm-source-psy-mt6375-tcpc` reports `voltage_max=12000000`,
`current_max=3000000`, active usb_type `C PD`; 11.8 V is ordinary
droop). The ~9.7 W observed input is not a fault — at this contract the
charge rate is capped by the 2 A `constant_charge_current` target
(~22%/h on the 8 Ah pack), not by the adapter or the contract.

**Measured 2026-08-23:** `constant_charge_current` 2000000→3150000 took
the pack branch from ~1.82 A @ 4.06 V to a stable **2.93–2.95 A @ 4.18 V**
within one sample interval (~12.3 W into the pack; capacity ticked 39→41%
in about three minutes ≈ 40%/h), input staying inside the 1.5 A AICR at
11.8 V and the hottest thermal zone at 46 °C under audit load. The
default remained at 2 A pending broader validation at that time; this
writable sysfs is the owner lever.

**Default policy updated after that hardware session:** since 2026-08-26,
the VBUS one-shot uses the measured **3150000 µA** target (~0.4C). The
2 A value remains available as the conservative owner choice, while users
can also write lower values for weaker packs or warmer conditions.

**Contract/profile audit (2026-08-29):** after a cable reconnect, the live
source advertised fixed 5 V/3 A, 9 V/3 A, 12 V/3 A, 15 V/3 A and
20 V/3.25 A plus PPS ranges 3.3–16 V/3.25 A and 3.3–21 V/3 A. The DC-1
correctly selected its highest compatible fixed PDO, **12 V/3 A**. Linux
TCPM's `tcpm_pd_select_pdo()` selects the matching source PDO with the most
power and prefers the higher voltage on a tie; jagar's sink PDO table stops
at 12 V because the MT6375 input's highest programmed OVP bucket is 14.5 V.
At 87%, the source-side meter showed about 11.6 V/1.32 A while the calibrated
fuel gauge measured 2.80–2.96 A into the 4.32–4.35 V pack. Those are
consistent: 3 A is the contract ceiling, not constant draw, and the battery
was already at the MT6375's 3.15 A charge-current register maximum before
normal CV taper. `dc1-charging-settings` now exposes this distinction in
Settings and explicitly warns on a 5 V/no-PD fallback.

The answering RT9471 at i2c7 `0x53` is the factory secondary charger in a
dual-charger topology, not unused mystery silicon. Its mainline node is
described but `CONFIG_CHARGER_RT9471` remains unset and GPIO151 parks its
active-low CE high when the driver eventually binds. Enabling the upstream
driver would assert CE and `CHG_EN` during probe. Do not do that until live
measurements establish its VBUS/BAT/SYS routing, the factory current-sharing
policy, combined thermals, and pack-temperature enforcement; the BQ78Z100 is
still silent, so blindly combining two nominal 3.15 A paths would discard the
very protection needed to justify the higher rate.

**2026-10-18 loaded recheck (running linux r65):** the main charger's
single-conversion ADC reported 11.919 V input, 1.273 A input current,
3.911–3.914 V battery voltage, 1.553–1.695 A battery charge current and a
99–100 °C charger junction during an all-core kernel build. The calibrated
PMIC gauge reported 1.530–1.671 A in the same samples. These are separate
chip readings, not an external meter measurement. `CHG_STAT1` bit 7 was
clear after reconnect, so MIVR was not active in those samples. The current
shortfall is real; this session does not isolate system demand from thermal
regulation. Do not raise thermal limits or combine charge paths to hide it.

A cable unplug/reconnect recovered the 12 V/2.5 A contract and positive
pack current. RT9471 ID was `0x69`, GPIO151 read output-high, `CHG_EN`
remained set in its inherited register state, and `VBUS_GD` stayed clear.
Its state changed from sleep (`0x00`) on battery to charge fault (`0x08`)
after reconnect. A set `CHG_EN` bit therefore does not establish an active
second charge path. The driver remains unbound; input routing and the fault
cause still require measurement.

The PD input policy also used the power-of-two-only `round_down()` helper
with a decimal 100 mV step. Kernel r67 replaces it with `rounddown()`: the
5/9/12 V contracts now compute MIVR floors of exactly 4.2/8.2/11.2 V.
The current request is rounded down to the chip's 25 mA step so encoding
cannot exceed a source budget between steps. Offline tests execute the
patched policy with an observing regmap backend. A guarded kernel-only r67
deployment booted and passed slot/package confirmation on 2026-10-19. At a
12 V/2.5 A contract, register `0x23` read `0x49` (11.2 V MIVR) and the MIVR
regulation flag was clear. With a local 500 mA charge cap retained for the
heat investigation, the PMIC gauge measured +457 mA, the board NTC 32.2 °C
and the hottest readable chip sensor 38.0 °C. These readings confirm the
deployed threshold and low-current charging, not a high-current rate fix or
independent pack-temperature enforcement.

Writable owner levers (confirmed present 2026-08-26):
`/sys/class/power_supply/mt6375-charger/{constant_charge_current,
constant_charge_voltage, input_current_limit, input_voltage_limit}`.
Device r92 exposes the two supported live current choices (2.00/3.15 A) and
the charging-mode/auto-update opt-out markers through the authenticated
Charging Profile panel; this packages existing policy and is not new hardware
evidence.

## Charging mode

The experimental OpenRC path in `dc1-base` 2.0.0-r13 leaves charge
regulation and USB PD negotiation to the kernel and MT6375. It changes
neither current targets nor thermal policy. There is no charging LED or
pack-temperature-based current control. See [thermal limits](thermal.md)
and the [owner instructions](../installation.md#charging-mode).

### Boot selection

During `boot`, `dc1-boot-mode` runs after local mounts and before GPU and
USB gadget setup. It uses [OpenRC's one-shot runlevel override](https://github.com/OpenRC/openrc/blob/0.64.3/src/openrc/rc.c)
to select `dc1-charging`. It preserves explicit overrides and defaults to
normal startup if the charging services are incomplete or if an unexpected
service or link is present in the shared sysinit or boot runlevels.

The selector requires `/var/lib/dc1/first-boot-apps-done`, no
`/var/lib/dc1/no-charging-mode` and no boot switch awaiting confirmation.
It reads LK's fresh 256 KiB ring at `0x7ffbf000` in memory. The last
`BOOT_REASON:` only counts if followed by `jump to linux kernel 64Bit`.
Never publish raw ring contents.

| LK reason | Decision |
| --- | --- |
| 1 (charger) | Eligible without a flag |
| 3, 4 or 5 (watchdog or warm reboot) | Always boot normally |
| 0, 2, 8, other, missing or incomplete | Require a clean-poweroff flag less than seven days old |

Only eligible boots wait up to three seconds for MT6375 `online=1` during
PD negotiation. The boot service consumes `/var/lib/dc1/poweroff-clean`
once on **every** boot, even a normal one. Restarting the service does
not repeat selection.

BusyBox runs `openrc shutdown` for poweroff and reboot alike.
The [elogind shutdown hook](https://github.com/elogind/elogind/blob/v255.24/src/login/logind-dbus.c)
stages an explicit poweroff intent in `/run`. The charging monitor uses
`dc1-poweroff` for the same purpose without elogind. The OpenRC stop
hook accepts the intent only during shutdown and within 90 seconds.
Other elogind shutdown verbs cancel it. A direct BusyBox poweroff bypasses
the intent hook, so only an authoritative charger reason qualifies next time.

### Runlevel and exits

The charging runlevel adds only `dc1-charging-monitor`, `dc1-rtcsync`
and `dc1-battery-state` to sysinit and boot. The common GPU and gadget
services skip setup. No USB networking, DHCP, NetworkManager, Bluetooth,
remote login, SDDM, Plasma, boot sync or scheduled updates run. Preserve
the existing hardware watchdog. A normal boot remains possible while
connected to power.

The monitor requires both `/run/dc1-charging-mode` and OpenRC softlevel
`dc1-charging`. It sets each frontlight's `bl_power` to 4, leaving
brightness intact. The display gate allows DRM to take over the retained
firmware image. The guarded `dc1-charging-display --off` helper requests
one white frame at the preferred 60 Hz mode, then disables the display.
An unsuccessful handoff leaves both exits available.

- The dedicated `dc1-pwrkey` evdev reader handles a short Power press
  and requests a warm reboot. Reader failures retry after five seconds.
- Seven consecutive one-second samples of `online=0` span six seconds
  and request orderly poweroff. Unknown or incomplete readings and a
  reconnect restart the count. A dock that drops VBUS for this long
  also triggers poweroff.

Before requesting either exit, the monitor atomically replaces the local
`/var/lib/dc1/last-charging-session` summary (mode `0644`). It records the
request, elapsed uptime, start and end percentage, highest sampled positive
gauge current while online and DRM helper result. Missing readings stay
unknown. The helper result cannot confirm the physical panel state. A failed
save leaves both exits available. Sampling and repeated retries of the
same exit cause no further writes.

### Hardware evidence

On the upgraded tablet with `dc1-base` 2.0.0-r14, the installed
`charging_ready` check accepted the OpenRC runlevel links and helpers.
Boot selection, synthetic power-key events and unplug handling have
offline coverage. Repeat entry, absence of network services, current,
physical panel shutdown and **both** exits on one published release.
Until then keep `hardware_verified=false`.

The earlier postmarketOS test on 2026-10-19 used kernel r67, device r105
and local r114 helpers. Two charger insertions produced LK reason 1.
With a 12 V supply and 500 mA cap, twelve samples measured +466.9 to
+489.0 mA into the battery. The board NTC peaked at 28.7 °C and the
hottest readable chip at 37.5 °C. Unplug triggered poweroff. Reconnection
entered charging again and Power returned to the desktop with reason 4.
Both frontlights reported off while the firmware battery image remained
visible. Those results apply only to that implementation and low cap.

## RTC

The built-in `rtc-s35390a` at i2c-8 registers as `rtc0` and initializes
system time. Its board alarm IRQ stays disabled: GPIO14 produced about
492 IRQ/s despite the chip reporting INT2 clear. Kernel `8f0bfe8f8a4c`
(package r48) removed the alarm IRQ and `wakeup-source` properties. The
2026-08-28 r48 check confirmed the IRQ storm was gone and timekeeping
continued normally. Do not re-enable this route for timed wake.

Kernel package r65 requires `CONFIG_RTC_DRV_MT6397=m`. The PMIC RTC node
already exists in the running DT; udev loads the module after the built-in
RTC and registers `rtc1`, named `mt6397-rtc mt6358-rtc`, without displacing
`rtc0`. Its wake capability is enabled. On 2026-10-02, the installed r65
build passed a 20-second awake alarm and automatically woke from two
systemd-managed s2idle cycles, including 237.2 seconds of recorded sleep.
Each produced one RTC alarm interrupt and wake through PMIC parent IRQ 152;
no power-key interrupt was recorded. See the [suspend record](suspend.md).

OpenRC `dc1-rtcsync` finds both clocks by their sysfs names. It keeps the
external timekeeper current and, only after `chronyc -n tracking` reports
normal synchronization, repairs a PMIC clock more than a second out.
It requires exactly one `mt6397-rtc mt6358-rtc`, wake enabled, the known
driver range, a supported system date and an empty `wakealarm`. It checks
readback and shares `/run/dc1-rtc.lock` with the timed sleep test. The
service checks after initial synchronization and then hourly. PMIC dates
after 2027-12-31 require separate qualification.

On 2026-12-12, an installed DC-1 upgraded to `dc1-base` 2.0.0-r14
reported 2083-02-21 on the PMIC while the external clock and chrony agreed
on 2026-12-12. With chrony synchronized and no alarm armed, restarting
only `dc1-rtcsync` corrected the PMIC on its first 60-second check.
The measured offset fell to zero seconds. The [awake alarm test](suspend.md#alpine-preflight-2026-12-12)
then passed. Automatic correction during a normal boot remains untested.

If preflight reports clock skew, verify system UTC and chrony first.
Allow the updated service to synchronize on a normal boot and repeat
`python3 tools/power/suspend-check.py`. Leave an existing alarm alone.
An unprivileged `hwclock` permission error alone does not establish a
clock failure. Follow the [controlled wake procedure](../../tools/power/README.md#timed-suspend-and-battery-comparison)
only with recovery available.
