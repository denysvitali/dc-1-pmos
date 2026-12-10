#!/usr/bin/env python3
"""Sample per-process CPU, context switches and IRQs over an idle window.

Snapshots /proc before and after the window, excluding this tool's own
process tree. Processes that exit inside the window are invisible; their
CPU shows up only in `unattributed_pct_one_cpu` (which excludes irq/softirq). --wakeups records sched_wakeup and
timer expiries into a private ftrace instance (sudo -n), read only after the
window so the reader does not wake itself, then removes the instance.
"""

import argparse
import collections
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dc1perf as P  # noqa: E402

WAKE_EVENTS = ["sched/sched_wakeup", "timer/hrtimer_expire_entry", "timer/timer_expire_entry"]


def snapshot():
    tasks, parent = {}, {}
    for p in os.listdir("/proc"):
        if not p.isdigit():
            continue
        try:
            for t in os.listdir(f"/proc/{p}/task"):
                stat = open(f"/proc/{p}/task/{t}/stat").read()
                r = stat.rfind(")")
                f = stat[r + 2:].split()
                status = open(f"/proc/{p}/task/{t}/status").read()
                v = int(re.search(r"^voluntary_ctxt_switches:\s+(\d+)", status, re.M).group(1))
                n = int(re.search(r"^nonvoluntary_ctxt_switches:\s+(\d+)", status, re.M).group(1))
                tasks[(int(p), int(t))] = (stat[stat.find("(") + 1:r], int(f[11]) + int(f[12]), v, n)
                if p == t:
                    parent[int(p)] = int(f[1])
        except (OSError, AttributeError, IndexError):
            pass
    return tasks, parent


def own_tree(parent):
    mine = {os.getpid()}
    changed = True
    while changed:
        changed = False
        for pid, pp in parent.items():
            if pp in mine and pid not in mine:
                mine.add(pid)
                changed = True
    return mine


def irqs():
    out = {}
    for line in open("/proc/interrupts").readlines()[1:]:
        f = line.split()
        n, i = 0, 1
        while i < len(f) and f[i].isdigit():
            n += int(f[i])
            i += 1
        out[f[0].rstrip(":")] = (n, " ".join(f[i:]))
    return out


def cpu_total():
    f = [int(x) for x in open("/proc/stat").readline().split()[1:]]
    return sum(f), f[3] + f[4], f[5] + f[6]


def wakeup_report(text, dt, top):
    wakee, waker, hr, tm = (collections.Counter() for _ in range(4))
    me = str(os.getpid())
    for comm, pid, ts, ev, rest in P.trace_lines(text):
        if ev == "sched_wakeup":
            m = re.search(r"comm=(.*) pid=(\d+)", rest)
            if m and m.group(2) != me:
                wakee[m.group(1)] += 1
                waker[comm] += 1
        elif ev in ("hrtimer_expire_entry", "timer_expire_entry"):
            m = re.search(r"function=(\S+)", rest)
            (hr if ev[0] == "h" else tm)[m.group(1) if m else "?"] += 1
    for kind, c in (("wakee", wakee), ("waker", waker), ("hrtimer", hr), ("timer", tm)):
        print(f"wakeups_total kind={kind} per_s={sum(c.values()) / dt:.1f}")
        for k, v in c.most_common(top):
            print(f"wakeups kind={kind} name={P.word(k)} per_s={v / dt:.1f}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seconds", type=float, default=30)
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--wakeups", action="store_true", help="count wakeups/timers (sudo -n)")
    ap.add_argument("--buffer-kb", type=int, default=4096, help="per-CPU trace buffer")
    a = ap.parse_args()

    P.lock()
    P.context()
    hz, ncpu = os.sysconf("SC_CLK_TCK"), os.cpu_count()
    trace = None
    if a.wakeups:
        trace = P.TraceInstance(WAKE_EVENTS, a.buffer_kb)
        trace.start()
    (ta, pa), ia, ca = snapshot(), irqs(), cpu_total()
    t0 = time.monotonic()
    time.sleep(a.seconds)
    (tb, pb), ib, cb = snapshot(), irqs(), cpu_total()
    dt = time.monotonic() - t0
    text, lost = trace.stop_and_read() if trace else ("", 0)

    total, idle, irq = cb[0] - ca[0], cb[1] - ca[1], cb[2] - ca[2]
    busy_ticks = total - idle
    one = 100 * ncpu / total  # ticks summed over CPUs -> % of one CPU
    skip = own_tree(pa) | own_tree(pb)
    procs = {}
    for key, (comm, cpu, v, n) in tb.items():
        if key[0] in skip:
            continue
        _, cpu0, v0, n0 = ta.get(key, (comm, 0, 0, 0))
        e = procs.setdefault(key[0], [comm, 0, 0, 0, collections.Counter()])
        if key[0] == key[1]:
            e[0] = comm
        e[1] += cpu - cpu0
        e[2] += v - v0
        e[3] += n - n0
        e[4][comm] += cpu - cpu0
    attributed = sum(e[1] for e in procs.values())
    print(f"system window_s={dt:.1f} busy_pct_all_cpus={100 * busy_ticks / total:.2f} "
          f"busy_pct_one_cpu={busy_ticks * one:.1f} irq_softirq_pct_one_cpu={irq * one:.1f} "
          f"unattributed_pct_one_cpu={(busy_ticks - irq) * one - 100 * attributed / hz / dt:.1f}")
    rows = sorted(procs.items(), key=lambda kv: -(kv[1][1] * 1000 + kv[1][2] + kv[1][3]))
    for pid, (comm, cpu, v, n, threads) in rows[:a.top]:
        th = ",".join(f"{P.word(k)}:{x}" for k, x in threads.most_common(3) if x)
        print(f"proc pid={pid} comm={P.word(comm)} cpu_pct_one_cpu={100 * cpu / hz / dt:.2f} "
              f"vcs_per_s={v / dt:.1f} ivcs_per_s={n / dt:.1f} top_threads_ticks={th or '-'}")
    deltas = sorted(((ib[k][0] - ia.get(k, (0, ""))[0], k) for k in ib), reverse=True)
    for n, k in deltas[:a.top]:
        if n:
            print(f"irq name={k} per_s={n / dt:.1f} desc={P.word(ib[k][1])}")
    if trace:
        print(f"# wakeup trace lost_events={lost}")
        wakeup_report(text, dt, a.top)


if __name__ == "__main__":
    P.run(main)
