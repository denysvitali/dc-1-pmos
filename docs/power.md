# Power and battery — the owner's guide

What to expect from the DC-1's battery and charging under this port, and
the levers you have. The measurement record behind every claim here is
[hw/power.md](hw/power.md); behavior of the headless charging mode is in
[installation.md](installation.md#charging-mode).

## Charging

Plug any USB-C source. Power Delivery is negotiated in the kernel (the
port declares 5 V/3 A, 9 V/3 A, 12 V/3 A sink capabilities; a 12 V
contract has been verified end-to-end), and the charger autonomously
runs CC/CV to the pack's 4.35 V limit — no userspace required. There is
no charging LED. Check measured current once booted. After first setup,
charger insertion can start the experimental [OpenRC charging
mode](installation.md#charging-mode). Press Power briefly to return to Plasma.

Open **Settings → Charging Profile** to see the negotiated profile, the
source's advertised fixed/PPS profiles, the programmed input and pack
limits, and the measured current into or out of the battery. The negotiated value is
available capacity, not instantaneous wall draw: a meter showing
11.6 V/1.3 A can coexist with a 12 V/3 A contract because the source supplies
only what the tablet presently consumes. If the panel says **5 V fallback**,
reconnect the cable; a healthy PD attach automatically selects the
highest-power compatible fixed profile (12 V/3 A on a capable source).
The same panel selects the live **Measured default (3.15 A)** or
**Conservative (2.00 A)** target and controls Headless charging, Automatic updates
and the opt-in Automatic sleep policy. These policy changes require
authorization.

**Last headless charge** shows the most recent recorded session. The peak
is the highest positive battery current sampled with a charger online.
No sample means the monitor did not observe a usable positive reading.
The exit request alone cannot establish that shutdown completed. An
unconfirmed display shutdown means the DRM helper failed or was still
running when the exit was requested.

Custom targets set outside the two presets are shown explicitly as
**Custom**, including the active current limit. The rate explanation
compares measured current with that target and flags possible voltage
taper without guessing a thermal cause. Pack temperature is shown only
when a present BQ gauge supplies it; an unavailable reading is explicit.
Board and charger temperatures are not battery-cell measurements.

**Default target:** 3.15 A. An earlier 12 V audit measured ~2.94 A into the
pack, roughly 40 %/h on the 8 Ah pack, with the hottest board zone at 46 °C.
This is a measured operating point, not a guaranteed rate. A later loaded
12 V session measured substantially less battery current and a 99–100 °C
charger junction. System load and charger temperature must be measured
alongside the rate; see the [measurement record](hw/power.md).
The 2026-10-20 bounded recheck held ~3.02 A through ten minutes of light
activity and five minutes of limited CPU0 load, with board NTC ≤37.5 °C
and charger junction ≤56 °C. This does not qualify all-core builds or
pack-cell temperature; see [the thermal record](hw/thermal.md#charging-at-the-normal-target).
Until the pack gauge answers, this
default cannot use live pack temperature as an independent control.

**Owner lever — charge rate.** Prefer the two profiles in Charging Profile.
The equivalent root commands are:

```sh
# ~3 A into the pack ≈ 40 %/h (measured; stays below the 1.5 A input
# limiter on the 12 V/3 A contract — hottest zone measured 46 °C):
echo 3150000 > /sys/class/power_supply/mt6375-charger/constant_charge_current

# back to the conservative setting:
echo 2000000 > /sys/class/power_supply/mt6375-charger/constant_charge_current
```

Values are microamps. `input_current_limit` next to it caps the input
side; a weak source simply delivers less (the charger folds back rather
than sagging). `2000000` gives the earlier conservative ~22 %/h rate. These
resets at boot — the default policy re-applies.

There is no supported faster setting today. The MT6375 charge-current field
tops out at 3.15 A. The RT9471 at i2c7 `0x53` is the factory secondary charge
path, but it remains deliberately disabled: its enable line, current sharing,
thermal behavior and interaction with the silent pack monitor have not been
measured on mainline. Enabling two chargers blindly is not a safe performance
toggle.

## The battery percentage

Real coulomb-counting from the PMIC (calibrated against the factory
5 mΩ shunt configuration), not a voltage guess. A clean shutdown records
the measured charge and a boot within ten minutes restores it before UPower,
so ordinary reboots do not manufacture a percentage jump. The record is
single-use and invalid, stale, crash, or long-power-off cases deliberately
fall back to voltage seeding. One caveat remains:

- the state of charge is measured against design capacity; nothing on this unit has
  learned the pack's real full-charge capacity yet (same missing gauge).

Installs running a kernel build older than r50 may see a second,
permanently-empty battery (`bq78z100-0`) in a battery UI — a cosmetic
artifact of the silent pack gauge, not a second battery. Current kernels
disable that gauge node, so it cannot register.

## Battery life today

Automatic suspend is disabled by default. On Alpine, the PMIC alarm fired
and disarmed while the tablet was awake. Wake from sleep with Plasma and
elogind still needs verification. The earlier r65 kernel passed two
systemd-managed s2idle cycles with automatic PMIC RTC wake. The longer cycle
recorded 237.2 seconds asleep with timekeeping frozen, no logind/journald/GDM
restart and retained GNOME input access. Panel TE and the display memory path
recovered. Physical display/touch confirmation on this build is still needed.
Wi-Fi reconnects after its known resume error. Hardware deep sleep and
battery-current savings have not been established. See the
[suspend record](hw/suspend.md) and [roadmap](roadmap.md).

Since kernel `76fb6baa` (2026-12-10) idle CPUs skip the periodic tick, which
cut idle timer interrupts from about 2200 to about 810 per second. The suspend
cycle has not been repeated on that kernel, and neither that saving nor the
cost of the compositor and app-launch CPU boosts has been measured as battery
current; see the [performance reference](hw/performance.md).

Run `python3 tools/power/suspend-check.py` from the repository for a
read-only check of the PMIC alarm clock and sleep prerequisites.
`--baseline 120` measures two minutes of screen-off battery use while
awake without setting an alarm. The separate `--awake-alarm 20` test
requires root and checks PMIC alarm delivery while the system stays awake.
For a real wake test and paired battery measurements, arrange local
recovery first and follow the
[timed test procedure](../tools/power/README.md#timed-suspend-and-battery-comparison).

## Automatic sleep

By default Plasma locks after five idle minutes. PowerDevil controls
screen blanking separately and ships with idle suspend disabled in every
power profile. Screen blanking alone does not suspend the system.

After verifying display redraw, touch and a reliable power-key wake after
suspend on the installed kernel, turn on **Settings → Charging Profile →
Automatic sleep**. This starts the opt-in `dc1-sleep-on-blank` service
immediately and persists across boots. It requests suspend after the DRM
screen and both frontlights have been off for 60 seconds **on battery**.
It waits for the fuel gauge to confirm discharge and defers while a
kernel switch is pending. A manual sleep during the same blank period or
a failed automatic attempt prevents another attempt until the screen
turns on. Plugged-in devices stay awake. Turning the switch off removes
the opt-in and stops the helper immediately.

The equivalent root commands are:

```sh
/usr/libexec/dc1-owner-settings auto-suspend on
/usr/libexec/dc1-owner-settings status
/usr/libexec/dc1-owner-settings auto-suspend off
```

Enabling sleep creates `/var/lib/dc1/enable-auto-suspend` and adds the
watcher to OpenRC's default runlevel. A restored marker alone does not
start it. The watcher asks elogind to suspend with `loginctl suspend`.
See the [suspend record](hw/suspend.md) for hardware acceptance.

A short power-key press blanks the panel and turns off the frontlights. The
current reduction from doing so has not been measured in a controlled quiet
session, so there is no reliable frontlight share of the battery budget yet.

## Thermal behavior

Charging and compute share thermal limits: all thirteen LVTS zones carry
hot/critical trips and the two board NTC zones actuate at 85/110 °C;
CPU and GPU throttle through cooling maps long before critical
shutdown. Nothing user-configurable here — it is recorded for
reassurance, in [hw/thermal.md](hw/thermal.md).
