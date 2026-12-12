#!/usr/bin/env python3
"""Read-only DC-1 sleep preflight. Only --suspend requests one timed s2idle cycle."""

import argparse
from contextlib import ExitStack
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
STATS = ("success", "fail", "failed_resume", "failed_resume_early", "failed_resume_noirq")
SERVICES = ("elogind", "NetworkManager", "sddm", "kwin_wayland", "plasmashell")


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


def interrupts():
    lines = read("proc/interrupts").splitlines()
    cpus = len(lines[0].split()) if lines else 0

    def irq(name):
        matches = [line.split() for line in lines if line.rstrip().endswith(" " + name)]
        require(len(matches) == 1 and cpus, f"cannot identify {name} interrupt")
        return matches[0]

    parent = irq("mt6358-irq")
    alarm = irq("mt6397-rtc")
    require("mt6358-irq" in alarm, "unexpected RTC interrupt controller")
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
    start = clock(rtc, delay)
    require(os.access(ROOT / LOGINCTL.lstrip("/"), os.X_OK), "loginctl unavailable")
    require(all(services().values()), "need elogind, NetworkManager, SDDM, KWin and Plasma running")
    counters()
    interrupts()
    battery()
    time.sleep(1.1)
    require(1 <= clock(rtc, delay) - start <= 3, "PMIC clock is not ticking normally")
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
    while boottime() - begin < delay:
        time.sleep(min(5, max(0, delay - (boottime() - begin))))
        end = battery()
        require(end is not None and screen_off(), "baseline interrupted by display or charger")
    elapsed = boottime() - begin
    require(abs(elapsed - (time.monotonic() - awake)) < 0.1, "unexpected sleep during baseline")
    current = average(start, end, elapsed)
    require(current is not None, "no measurable discharge in baseline")
    report(awake_ma=current, elapsed_s=round(elapsed, 3), used_uah=start - end)
    return current


def cycle(rtc, delay, reference):
    before = counters()
    parent, irqs = interrupts()
    pids = services()
    require(all(pids.values()), "desktop services unavailable")
    wifi = wifi_carrier()
    start = battery()
    if reference is not None:
        require(start is not None and screen_off(), "comparison requires screen off on battery")

    alarm = rtc / "wakealarm"
    target = clock(rtc, delay) + delay
    pending = False
    alarm.write_text(f"{target}\n", encoding="ascii")
    try:
        require(read(alarm) == str(target), "PMIC alarm readback mismatch")
        remaining = target - int(read(rtc / "since_epoch"))
        require(delay - 2 <= remaining <= delay, "RTC moved while arming alarm")
        begin = boottime()
        awake = time.monotonic()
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
        elif read(rtc / "name") == PMIC and read(alarm) == str(target):
            alarm.write_text("0\n", encoding="ascii")
            require(not read(alarm), "could not clear PMIC test alarm")

    delta = {key: after[key] - before[key] for key in STATS}
    slept = elapsed - running
    rtc_irqs = interrupts()[1] - irqs
    try:
        wake_irq = int(read("sys/power/pm_wakeup_irq"))
    except (OSError, ValueError):
        wake_irq = None
    time.sleep(8)  # Allow userspace and Wi-Fi to recover before checking them.
    now = services()
    changed = [name for name in SERVICES if sorted(pids[name]) != sorted(now[name])]
    wifi_after = wifi_carrier()
    current = average(start, end, elapsed)
    passed = (delta["success"] == 1 and not any(delta[k] for k in STATS[1:])
              and delay - 15 <= slept <= delay + 2 and rtc_irqs == 1 and wake_irq == parent
              and not changed and (not wifi or wifi_after))
    report(cycle_ok=passed, stats=delta, slept_s=round(slept, 3), monotonic_s=round(running, 3),
           boottime_s=round(elapsed, 3), pmic_irq=parent, wake_irq=wake_irq, rtc_irqs=rtc_irqs,
           changed_processes=changed, wifi_carrier=[wifi, wifi_after], cycle_ma=current,
           used_uah=start - end if start is not None and end is not None else None)
    print("Check the panel physically. Wake it if blank, confirm redraw, unlock and test touch. "
          "Verify Wi-Fi traffic separately.", file=sys.stderr)
    require(passed, "RTC wake or resume checks failed")
    if reference is not None:
        require(stayed_off and current is not None, "incomparable display or discharge state")
        report(awake_minus_cycle_ma=round(reference - current, 1))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--baseline", type=int, metavar="SECONDS", help="measure screen-off discharge without sleeping")
    mode.add_argument("--suspend", type=int, metavar="SECONDS", help="arm PMIC wake and suspend (30–300 s)")
    parser.add_argument("--compare", action="store_true", help="measure a matching screen-off awake baseline")
    args = parser.parse_args()
    if args.compare and args.suspend is None:
        parser.error("--compare requires --suspend")
    if args.baseline is not None:
        if not 30 <= args.baseline <= 300:
            parser.error("baseline must be 30–300 seconds")
        baseline(args.baseline)
        return
    if args.suspend is not None and not 30 <= args.suspend <= 300:
        parser.error("alarm delay must be 30–300 seconds")
    if args.suspend is None:
        rtc = preflight(30)
        report(preflight="ready", pmic=rtc.name, kernel=os.uname().release)
        return
    require(os.geteuid() == 0, "--suspend requires root and local recovery")
    reference = None
    if args.compare:
        preflight(args.suspend)
        reference = baseline(args.suspend)
    with ExitStack() as locks:
        for name in ("dc1-rtc", "dc1-boot-sync"):
            lock = locks.enter_context((ROOT / f"run/{name}.lock").open("a"))
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        rtc = preflight(args.suspend)
        report(request="one timed s2idle", delay_s=args.suspend, pmic=rtc.name,
               kernel=os.uname().release)
        cycle(rtc, args.suspend, reference)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"suspend-check: {exc}")
