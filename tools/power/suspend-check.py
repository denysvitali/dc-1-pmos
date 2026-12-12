#!/usr/bin/env python3
"""Read-only DC-1 preflight by default. Test a PMIC alarm awake or in s2idle."""

import argparse
from contextlib import ExitStack, contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


ROOT = Path("/")
PMIC = "mt6397-rtc mt6358-rtc"
LOGINCTL = "/usr/bin/loginctl"
RESUME_FAILURES = ("failed_resume", "failed_resume_early", "failed_resume_noirq")
STATS = ("success", "fail", *RESUME_FAILURES)
SERVICES = ("elogind", "NetworkManager", "sddm", "kwin_wayland", "plasmashell")

# CMD53, function 1, incrementing byte mode, four bytes. The high bit
# distinguishes a write. mt7921s_mcu_drv_pmctrl claims the host throughout.
OWNERSHIP = {
    0x94000804: "whlpcr_write",
    0x14000804: "whlpcr_read",
    0x1402e804: "d2hrm3r_read",
}


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def report(**fields):
    print(json.dumps(fields, sort_keys=True), flush=True)


def read(path):
    return (ROOT / path).read_text(encoding="ascii").strip().rstrip("\0")


def boottime():
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def clock(rtc, delay):
    require(read(rtc / "name") == PMIC, "PMIC RTC identity changed")
    require(read(rtc / "device/power/wakeup") == "enabled", "PMIC wake is disabled")
    require(not read(rtc / "wakealarm"), "PMIC already has an alarm, leaving it untouched")
    now = int(read(rtc / "since_epoch"))
    skew = now - int(time.time())
    require(abs(skew) <= 2,
            f"PMIC {rtc.name} skew {skew:+d}s. Check system time and chrony, then "
            "verify PMIC synchronization as described in docs/hw/power.md#rtc.")
    limits = re.fullmatch(r"\[(-?\d+),(\d+)\]", read(rtc / "range"))
    require(limits and max(int(limits[1]), 1735689600) <= now
            and now + delay <= min(int(limits[2]), 1830297599),
            "alarm outside qualified PMIC range (2025–2027 UTC)")
    return now


def counters():
    values = {key: int(read(f"sys/power/suspend_stats/{key}")) for key in STATS}
    require(min(values.values()) >= 0, "invalid suspend counters")
    return values


def last_resume_error(delta):
    """The kernel keeps the previous failure even after a successful cycle."""
    if not any(delta[k] > 0 for k in RESUME_FAILURES):
        return None
    try:
        step = read("sys/power/suspend_stats/last_failed_step")
        counter = "failed_" + step
        if counter not in RESUME_FAILURES or delta[counter] <= 0:
            return None
        device = read("sys/power/suspend_stats/last_failed_dev")
    except (OSError, UnicodeError):
        return None
    # Only include SDIO bus addresses. Other device names can contain serials.
    result = {"step": step}
    if re.fullmatch(r"mmc[0-9]+:[0-9a-fA-F]{4}:[1-7]", device):
        result["sdio_device"] = device
        try:
            link = ROOT / "sys/bus/sdio/devices" / device / "driver"
            result["driver"] = link.readlink().name
        except OSError:
            pass  # The driver may still be recovering.
    return result


def interrupts():
    lines = read("proc/interrupts").splitlines()
    cpus = len(lines[0].split()) if lines else 0

    def irq(name):
        matches = [line.split() for line in lines if line.rstrip().endswith(" " + name)]
        require(len(matches) == 1 and cpus, f"cannot identify {name} interrupt")
        return matches[0]

    parent = irq("mt6358-irq")
    alarm = irq("mt6397-rtc")
    require(len(alarm) > cpus + 1 and alarm[cpus + 1] == "mt6358-irq"
            and all(value.isdigit() for value in alarm[1:cpus + 1]),
            "unexpected RTC interrupt controller or counters")
    return int(parent[0].rstrip(":")), sum(map(int, alarm[1:cpus + 1]))


def services():
    processes = {name: [] for name in SERVICES}
    for path in (ROOT / "proc").glob("[0-9]*/comm"):
        try:
            name = path.read_bytes().strip().decode("ascii", "replace")
        except FileNotFoundError:
            continue
        if name in processes:
            processes[name].append(path.parent.name)
    return processes


def wifi_carrier():
    try:
        return read("sys/class/net/wlan0/carrier") == "1"
    except OSError:
        # A disabled interface may reject carrier reads.
        return False


@contextmanager
def wifi_trace():
    """Trace only this card in a new tracefs instance. Never alter the global tracer."""
    card = ROOT / "sys/bus/sdio/devices/mmc1:0001:1"
    require(read(card / "vendor") == "0x037a" and read(card / "device") == "0x7902"
            and (card / "driver").readlink().name == "mt7921s"
            and (ROOT / "sys/class/net/wlan0/device").samefile(card), "expected MT7902 on mmc1")
    pm = 'device == "mmc1:0001:1" && driver == "mt7921s"'
    cmd = 'name == "mmc1" && cmd_opcode == 53'
    args = " || ".join(f"cmd_arg == {arg:#x}" for arg in OWNERSHIP)
    # The completion event lacks cmd_arg. Pair it by request ID when reading.
    filters = {
        "power/device_pm_callback_start": pm,
        "power/device_pm_callback_end": pm,
        "mmc/mmc_request_start": f"{cmd} && ({args})",
        "mmc/mmc_request_done": f"{cmd} && (bytes_xfered <= 4 || cmd_err != 0 || data_err != 0)",
    }
    instance = ROOT / f"sys/kernel/tracing/instances/dc1-wifi-{os.getpid()}"
    instance.mkdir()
    try:
        (instance / "tracing_on").write_text("0\n")
        (instance / "trace_clock").write_text("mono\n")
        (instance / "buffer_size_kb").write_text("512\n")
        for event, rule in filters.items():
            path = instance / "events" / event
            (path / "filter").write_text(rule + "\n")
            (path / "enable").write_text("1\n")
        # If the connection dies and the process is killed during suspend,
        # let the kernel stop recording on close even without Python cleanup.
        (instance / "options/disable_on_free").write_text("1\n")
        with (instance / "free_buffer").open("w"):
            (instance / "tracing_on").write_text("1\n")
            require(read(instance / "tracing_on") == "1", "could not start Wi-Fi trace")
            yield instance
    finally:
        instance.rmdir()  # tracefs disables all events and disposes of the buffer.


def wifi_summary(lines):
    """Count completed register accesses inside the normal bus resume callback only."""
    active = False
    pending = None
    result = None
    counts = dict.fromkeys(OWNERSHIP.values(), 0)
    errors = 0
    first_error = None
    incomplete = {"status": "incomplete"}
    for line in lines:
        if "device_pm_callback_start: mt7921s mmc1:0001:1," in line:
            if active:
                return incomplete
            if line.rstrip().endswith(", bus [resume]"):
                if result is not None:
                    return incomplete
                active = True
        if not active:
            continue
        if "device_pm_callback_end: mt7921s mmc1:0001:1," in line:
            end = re.search(r", err=(-?\d+)\s*$", line)
            if pending or not end:
                return incomplete
            result = dict(status="complete", callback_errno=int(end[1]),
                          transfer_errors=errors, first_error=first_error, **counts)
            active = False
        elif "mmc_request_start: mmc1:" in line:
            start = re.search(r"mmc_request\[([0-9a-f]+)\]: cmd_opcode=53 cmd_arg=(0x[0-9a-f]+) ", line)
            if pending or not start or int(start[2], 16) not in OWNERSHIP:
                return incomplete
            pending = start[1], OWNERSHIP[int(start[2], 16)]
        elif pending and "mmc_request_done: mmc1:" in line:
            done = re.search(r"mmc_request\[([0-9a-f]+)\]: cmd_opcode=53 cmd_err=(-?\d+) "
                             r"cmd_resp=(0x[0-9a-f]+) .* bytes_xfered=(\d+) data_err=(-?\d+)", line)
            if not done or done[1] != pending[0]:
                return incomplete
            counts[pending[1]] += 1
            # mmc_io_rw_extended checks command, data and R5 errors.
            cmd, data, r5, size = int(done[2]), int(done[5]), int(done[3], 16) & 0xb00, int(done[4])
            if cmd or data or r5 or size != 4:
                errors += 1
                if first_error is None:
                    first_error = dict(access=pending[1], cmd_errno=cmd, data_errno=data,
                                       r5_errors=r5, transferred=size)
            pending = None
    return result or incomplete


def finish_wifi_trace(instance):
    (instance / "tracing_on").write_text("0\n")
    stats_files = list((instance / "per_cpu").glob("cpu*/stats"))
    if not stats_files:
        return {"status": "unavailable"}
    for stats in stats_files:
        if re.search(r"^(?:overrun|commit overrun|dropped events):\s*[1-9]", read(stats), re.M):
            return {"status": "overflow"}
    with (instance / "trace").open(encoding="ascii", errors="replace") as lines:
        return wifi_summary(lines)


def battery():
    fg = "sys/class/power_supply/mt6358-fg/"
    online = read("sys/class/power_supply/mt6375-charger/online")
    require(online in ("0", "1"), "unknown charger status")
    if online == "1":
        return None
    require(read(fg + "status") == "Discharging" and 30 <= int(read(fg + "capacity")) <= 100,
            "require external power or a discharging battery at 30% or more")
    charge = int(read(fg + "charge_counter"))
    require(0 < charge <= int(read(fg + "charge_full_design")), "invalid battery charge")
    return charge


def screen_off():
    for pattern, state in (("drm/*/dpms", "Off"), ("backlight/*/bl_power", "4")):
        paths = list((ROOT / "sys/class").glob(pattern))
        if not paths or not all(read(path) == state for path in paths):
            return False
    return True


def preflight(delay):
    require(read("sys/firmware/devicetree/base/model") == "Daylight Computer DC-1", "wrong board")
    require("mem" in read("sys/power/state").split() and read("sys/power/mem_sleep") == "[s2idle]"
            and "[none]" in read("sys/power/pm_test").split(), "require s2idle with pm_test off")
    for marker in ("run/dc1-boot-sync.pending", "var/lib/dc1/boot-sync-attempted",
                   "var/lib/dc1/local-kernel/pending.json", "var/lib/dc1/enable-auto-suspend",
                   "run/openrc/started/dc1-sleep-on-blank"):
        try:
            (ROOT / marker).lstat()
        except FileNotFoundError:
            continue
        raise RuntimeError(f"resolve pending boot switch or turn off automatic sleep first (/{marker})")
    rtcs = [p for p in (ROOT / "sys/class/rtc").glob("rtc[0-9]*") if read(p / "name") == PMIC]
    require(len(rtcs) == 1, "expected exactly one MT6358 PMIC RTC")
    rtc = rtcs[0]
    require(os.access(ROOT / LOGINCTL.lstrip("/"), os.X_OK), "loginctl unavailable")
    require(all(services().values()), "need elogind, NetworkManager, SDDM, KWin and Plasma running")
    counters()
    interrupts()
    battery()
    start = clock(rtc, delay)
    begin = boottime()
    awake = time.monotonic()
    time.sleep(1.1)
    ticks = clock(rtc, delay) - start
    elapsed = boottime() - begin
    require(abs(elapsed - (time.monotonic() - awake)) < 0.1, "unexpected sleep during preflight")
    require(ticks > 0 and abs(ticks - elapsed) <= 1, "PMIC clock is not ticking normally")
    return rtc


def average(start, end, elapsed):
    if start is None or end is None or end >= start:
        return None
    # µAh / seconds * 3.6 = mA. Include suspend entry and resume in the interval.
    return round((start - end) * 3.6 / elapsed, 1)


def baseline(delay):
    start = battery()
    require(start is not None and screen_off(), "comparison requires screen off on battery")
    begin = boottime()
    awake = time.monotonic()
    elapsed = 0
    while elapsed < delay:
        time.sleep(min(5, delay - elapsed))
        end = battery()
        require(end is not None and screen_off(), "baseline interrupted by display or charger")
        elapsed = boottime() - begin
    require(abs(elapsed - (time.monotonic() - awake)) < 0.1, "unexpected sleep during baseline")
    current = average(start, end, elapsed)
    require(current is not None, "no measurable discharge in baseline")
    report(awake_ma=current, elapsed_s=round(elapsed, 3), used_uah=start - end)
    return current


def clear_alarm(rtc, target):
    alarm = rtc / "wakealarm"
    if read(rtc / "name") == PMIC and read(alarm) == str(target):
        alarm.write_text("0\n", encoding="ascii")
        require(not read(alarm), "could not clear PMIC test alarm")


def arm(rtc, delay):
    alarm = rtc / "wakealarm"
    target = clock(rtc, delay) + delay
    # A failed write (e.g. EBUSY) gives us no ownership of an existing alarm.
    alarm.write_text(f"{target}\n", encoding="ascii")
    try:
        require(read(alarm) == str(target), "PMIC alarm readback mismatch")
        remaining = target - int(read(rtc / "since_epoch"))
        require(delay - 2 <= remaining <= delay, "RTC moved while arming alarm")
    except BaseException:
        clear_alarm(rtc, target)
        raise
    return target


def awake_alarm(rtc, delay):
    before = counters()
    parent, irqs = interrupts()
    begin = boottime()
    awake = time.monotonic()
    target = arm(rtc, delay)
    try:
        # The RTC rounds down to whole seconds. Allow one tick of rounding,
        # then watch for a duplicate IRQ for one second after the first.
        first = None
        while boottime() - begin < delay + 2:
            time.sleep(0.25)
            alarm = read(rtc / "wakealarm")
            require(alarm in ("", str(target)), "PMIC alarm replaced")
            if interrupts()[1] != irqs:
                first = boottime() - begin
                time.sleep(1)
                break
            require(alarm or boottime() - begin >= delay - 1.1, "PMIC alarm disappeared early")
        elapsed = boottime() - begin
        running = time.monotonic() - awake
        controller, count = interrupts()
        disarmed = not read(rtc / "wakealarm")
        unchanged = counters() == before
        passed = (first is not None and delay - 1.1 <= first <= delay + 2
                  and elapsed <= delay + 3.5 and abs(elapsed - running) < 0.1 and unchanged
                  and controller == parent and count - irqs == 1
                  and disarmed and clock(rtc, 0) >= target)
    finally:
        clear_alarm(rtc, target)
    report(awake_alarm_ok=passed, rtc_irqs=count - irqs, alarm_disarmed=disarmed,
           irq_after_s=round(first, 3) if first is not None else None,
           boottime_s=round(elapsed, 3), monotonic_s=round(running, 3),
           suspend_stats_unchanged=unchanged)
    require(passed, "awake alarm check failed, do not attempt timed suspend")


def cycle(rtc, delay, reference, trace=None):
    before = counters()
    parent, irqs = interrupts()
    pids = services()
    require(all(pids.values()), "desktop services unavailable")
    wifi = wifi_carrier()
    start = battery()
    if reference is not None:
        require(start is not None and screen_off(), "comparison requires screen off on battery")

    pending = False
    begin = boottime()
    awake = time.monotonic()
    target = arm(rtc, delay)
    try:
        pending = True
        request = subprocess.run([LOGINCTL, "--no-ask-password", "suspend"], timeout=15)
        if request.returncode:
            pending = False
            raise RuntimeError(f"loginctl exited {request.returncode}")
        # elogind may return before the freezer starts. Keep the alarm armed
        # until the kernel accounts for the attempt, even after a fast reply.
        while True:
            after = counters()
            if any(after[k] != before[k] for k in ("success", "fail")):
                pending = False
                break
            require(boottime() - begin < delay + 15, "no completed suspend before deadline")
            time.sleep(0.25)
        elapsed = boottime() - begin
        running = time.monotonic() - awake
        end = battery()
        stayed_off = screen_off() if reference is not None else None
    finally:
        # An interrupted client cannot cancel an already queued suspend.
        # Keep the one-shot wake armed until expiry if completion is unknown.
        if pending and int(read(rtc / "since_epoch")) < target:
            print("Suspend unresolved. Leaving the timed wake armed until expiry.", file=sys.stderr)
        else:
            clear_alarm(rtc, target)

    delta = {key: after[key] - before[key] for key in STATS}
    slept = elapsed - running
    resume_error = last_resume_error(delta)
    wifi_at_resume = wifi_carrier()
    controller, count = interrupts()
    rtc_irqs = count - irqs
    try:
        wake_irq = int(read("sys/power/pm_wakeup_irq"))
    except (OSError, ValueError):
        wake_irq = None
    wifi_result = None
    if trace is not None:
        try:
            wifi_result = finish_wifi_trace(trace)
        except OSError:
            wifi_result = {"status": "unavailable"}
    time.sleep(8)  # Allow userspace and Wi-Fi to recover before checking them.
    now = services()
    changed = [name for name in SERVICES if sorted(pids[name]) != sorted(now[name])]
    wifi_after = wifi_carrier()
    current = average(start, end, elapsed)
    wake_ok = (delta["success"] == 1 and delta["fail"] == 0
               and delay - 15 <= slept <= delay + 2 and rtc_irqs == 1 and wake_irq == parent == controller)
    trace_ok = (wifi_result is None or
                (wifi_result["status"] == "complete" and not wifi_result["callback_errno"]
                 and not wifi_result["transfer_errors"]))
    passed = (wake_ok and trace_ok and not any(delta[k] for k in RESUME_FAILURES)
              and not changed and (not wifi or wifi_after))
    report(cycle_ok=passed, rtc_wake_ok=wake_ok, last_resume_error=resume_error,
           stats=delta, slept_s=round(slept, 3), monotonic_s=round(running, 3),
           boottime_s=round(elapsed, 3), pmic_irq=parent, wake_irq=wake_irq, rtc_irqs=rtc_irqs,
           changed_processes=changed, wifi_carrier=[wifi, wifi_after],
           wifi_carrier_at_resume=wifi_at_resume, wifi_resume=wifi_result, cycle_ma=current,
           used_uah=start - end if start is not None and end is not None else None)
    print("Check the panel physically. Wake it if blank, confirm redraw, unlock and test touch. "
          "Verify Wi-Fi traffic separately.", file=sys.stderr)
    require(wake_ok, "RTC wake checks failed")
    require(passed, "RTC wake confirmed, resume checks failed")
    if reference is not None:
        require(stayed_off and current is not None, "incomparable display or discharge state")
        report(awake_minus_cycle_ma=round(reference - current, 1))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--baseline", type=int, metavar="SECONDS", help="measure screen-off discharge without sleeping")
    mode.add_argument("--awake-alarm", type=int, metavar="SECONDS", help="test a PMIC alarm while awake (10–60 s)")
    mode.add_argument("--suspend", type=int, metavar="SECONDS", help="arm PMIC wake and suspend (30–300 s)")
    parser.add_argument("--compare", action="store_true", help="measure a matching screen-off awake baseline")
    parser.add_argument("--trace-wifi", action="store_true", help="trace MT7902 ownership during --suspend")
    args = parser.parse_args()
    if args.compare and args.suspend is None:
        parser.error("--compare requires --suspend")
    if args.trace_wifi and (args.suspend is None or args.compare):
        parser.error("--trace-wifi requires --suspend without --compare")
    if args.baseline is not None:
        if not 30 <= args.baseline <= 300:
            parser.error("baseline must be 30–300 seconds")
        baseline(args.baseline)
        return
    if args.awake_alarm is not None and not 10 <= args.awake_alarm <= 60:
        parser.error("awake alarm delay must be 10–60 seconds")
    if args.suspend is not None and not 30 <= args.suspend <= 300:
        parser.error("suspend delay must be 30–300 seconds")
    delay = args.suspend or args.awake_alarm
    if delay is None:
        rtc = preflight(30)
        report(preflight="ready", pmic=rtc.name, kernel=os.uname().release)
        return
    require(os.geteuid() == 0, "arming a PMIC wake alarm requires root")
    reference = None
    if args.compare:
        preflight(args.suspend)
        reference = baseline(args.suspend)
    with ExitStack() as locks:
        for name in ("dc1-rtc", "dc1-boot-sync"):
            lock = locks.enter_context((ROOT / f"run/{name}.lock").open("a"))
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        rtc = preflight(delay)
        report(request="awake alarm" if args.awake_alarm else "one timed s2idle", delay_s=delay, pmic=rtc.name,
               kernel=os.uname().release)
        if args.awake_alarm:
            awake_alarm(rtc, delay)
        else:
            trace = locks.enter_context(wifi_trace()) if args.trace_wifi else None
            cycle(rtc, delay, reference, trace)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"suspend-check: {exc}")
