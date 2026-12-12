# Power measurements

## Timed suspend and battery comparison

Run this **read-only** preflight on the tablet without sudo. It checks the
board, s2idle selection, running desktop services, pending boot changes,
battery level, suspend counters and the PMIC alarm route. An existing alarm,
a disabled wake source or a PMIC clock more than two seconds from system time
blocks the test. See the [RTC checks](../../docs/hw/power.md#rtc) for clock
problems. The tool never sets either RTC's time.

```sh
python3 tools/power/suspend-check.py
```

To measure screen-off discharge independently of the wake clock, disconnect
external power, leave the display blank and run the following read-only
sample. It checks for a discharging battery at 30% or above, a dark display
and no intervening sleep. The duration can be 30–300 seconds.

```sh
python3 tools/power/suspend-check.py --baseline 120
```

Before trying suspend, test the PMIC alarm **while the tablet stays awake**.
Turn Automatic sleep off and finish any pending boot switch first. Keep the
tablet awake and avoid other alarm operations during the test.

```sh
sudo python3 tools/power/suspend-check.py --awake-alarm 20
```

`--awake-alarm` accepts 10–60 seconds and runs separately from `--baseline`,
`--suspend` and `--compare`. Both alarm tests require root, take the RTC and
boot sync locks, repeat preflight and verify their alarm by reading it back.
The awake test never requests sleep. It checks for one MT6358 RTC interrupt
near the deadline, waits one further second to catch a duplicate, then
checks that the alarm disarmed itself. Elapsed boottime and monotonic time
must agree and kernel suspend counters must stay unchanged. Cleanup clears
only a matching test alarm.

Look for `"awake_alarm_ok": true` in the JSON output. Stop if the test fails.
A pass establishes awake alarm delivery only. Wake from sleep still needs
a separate test.

**Only attempt a real cycle with local recovery arranged.** Save your work,
turn Automatic sleep off, finish updates and keep the gadget bound. A failed
wake can strand the tablet with no remote access. The watchdog stops during
suspend. A ready preflight cannot guarantee recovery. Start with external
power and a person watching the panel.

```sh
sudo python3 tools/power/suspend-check.py --suspend 30
```

`--suspend` takes a delay of 30–300 seconds. It arms and verifies a single
MT6358 alarm, then asks elogind to suspend once. It leaves sleep policy
unchanged. The tool waits for kernel completion even if `loginctl` returns
immediately. It clears only its own matching alarm. If a request may still
be queued after an interruption, the alarm remains armed until expiry.
Avoid concurrent RTC operations or other suspend requests.

The JSON report separates the wake source from the rest of resume.

- `rtc_wake_ok` requires exactly one successful suspend, no failed
  suspend, sleep between 15 seconds short of the target and 2 seconds
  over it, one alarm interrupt and a matching PMIC wake IRQ.
  Sleep time is the difference between elapsed
  `CLOCK_BOOTTIME` and `CLOCK_MONOTONIC`.
- `cycle_ok` also requires no new kernel resume errors, unchanged desktop
  and service PIDs and recovery of any existing Wi-Fi carrier. A false
  result exits with an error and suppresses the battery comparison.
- `last_resume_error` reports a matching kernel step only when its error
  counter increased. For SDIO, it includes the function address and
  driver when available. The kernel retains old failure details across
  later successful cycles.
- `wifi_carrier_at_resume` samples the link when userspace first observes
  completion. `wifi_carrier` gives the samples before sleep and after an
  eight-second recovery interval. Carrier alone cannot verify traffic.

Inspect the panel, wake it if blank, confirm redraw, unlock and test touch.
Check Wi-Fi traffic separately. Record observations with the kernel and APK
versions as in the [suspend guide](../../docs/hw/suspend.md).

After a successful short test, compare awake and suspended use on battery.
Keep the workload and network stable. Begin with at least 30% charge, the
panel blank and frontlights off. Use a terminal reachable with the screen
off and keep local recovery available.

```sh
sudo python3 tools/power/suspend-check.py --suspend 240 --compare
```

The tool first samples an awake baseline for the selected delay. It checks
the display and charger every five seconds during that baseline and at the
cycle boundaries. Leave the tablet untouched until both measurements finish.
`awake_ma` and `cycle_ma` use the fuel gauge's charge counter change in µAh
divided by each actual boottime interval. The cycle includes suspend entry
and resume. Positive `awake_minus_cycle_ma` means the cycle consumed less
average current. Repeat under similar conditions before drawing conclusions.
Missing discharge, a changed display or charger state or a failed wake
prevents a comparison.

### Tracing MT7902 resume

To investigate the [SDIO resume failure](../../docs/hw/wireless.md#sdio-resume)
on the installed kernel, run one short cycle with tracing. Use the same
awake alarm check, external power and local recovery precautions as above.
Tracing adds work during resume, so it cannot be combined with `--compare`.

```sh
sudo python3 tools/power/suspend-check.py --suspend 30 --trace-wifi
```

Before arming the alarm, the tool verifies that `wlan0` uses the MT7902 on
`mmc1:0001:1` and creates a separate tracefs instance under
`/sys/kernel/tracing/instances`. It filters power callbacks and SDIO CMD53
events, stops recording after wake and removes the instance on normal
exit or a handled error. If the process is killed, the kernel stops
recording when the trace descriptor closes. An inactive instance can
remain until reboot. The global tracer stays untouched. Only the summary
goes to stdout.

Read `wifi_resume` alongside `rtc_wake_ok` and `cycle_ok`. The summary
counts four-byte transfers inside the normal `mt7921s` bus resume callback.
It excludes the firmware reset that can follow a failure. With
`status=complete`, `callback_errno=-5` and a matching `driver own failed`
message, use the following checks in order.

| Observation | Interpretation |
| --- | --- |
| Nonzero `transfer_errors` | Inspect `first_error` for the access, command or data error, SDIO R5 error bits or short transfer. |
| A `whlpcr_write`, repeated `whlpcr_read`, zero `d2hrm3r_read` | The driver kept polling WHLPCR for ownership. |
| Repeated `d2hrm3r_read` | The driver reached the firmware mailbox acknowledgement poll. |

For the [r16 MT7902 change](../../docs/hw/wireless.md#sdio-resume), expect
`status=complete`, `callback_errno=0`, no transfer errors and zero for
all three access counts when the driver retains ownership. A missing
callback gives `status=incomplete`. Confirm there was no firmware reload
and check Wi-Fi traffic after wake.

The trace records requests and completions. It cannot show the register
values or explain why firmware failed to respond. Missing or ambiguous
callbacks, lost events and transfer errors fail the traced cycle even
if Wi-Fi recovers. The usual wake and service checks still apply.

## Charging measurements

`charge-monitor.py` emits JSON lines with calibrated pack current, the
negotiated PD ceiling, the configured limits, and all board/SoC thermal
zones. It does not change charging, CPU or thermal policy. Output can include
device state: keep raw captures outside Git and summarize reviewed results.

```sh
python3 tools/power/charge-monitor.py --duration 600 --interval 15 > /tmp/charge.jsonl
```

On the DC-1, the optional `--adc` flag also reads the main MT6375 charger's
VBUS, VBAT, IBUS, IBAT and internal junction temperature. This requires root
and `i2ctransfer`. It issues single-shot channel selections on i2c5 `0x34`,
register `0xa6`, only when the ADC is already enabled and idle. It refuses
to enable the ADC or replace a busy conversion. Run only one ADC collector
at a time; do not combine it with another ADC diagnostic.

```sh
sudo python3 tools/power/charge-monitor.py --adc --duration 600 --interval 15 > /tmp/charge-adc.jsonl
```

`thermal_mc` values are millidegrees Celsius. Power-supply values retain
sysfs microvolt/microamp units; `adc` names carry their units explicitly.
An unreadable thermal sample is `null`, and an ADC failure is `adc_error`,
never a made-up zero. Board and charger temperatures are **not pack-cell
temperature**. This collector provides evidence, not a temperature-based
charging controller or permission to enable the RT9471 secondary path.

Read [power hardware](../../docs/hw/power.md) and
[thermal](../../docs/hw/thermal.md) before deliberately adding load. On the
live tablet use bounded load and stop that load if it heats the device;
do not defeat thermal protection or silently change the owner's charge rate.
