#!/usr/bin/env python3
"""Measure compositor frame pacing while a probe window animates.

Wakes the screen (PowerDevil), holds a screen-saver/power inhibit through
kde-inhibit for exactly the probe's lifetime, raises the probe with a
temporary KWin script, and records page-flip completions and GPU scheduler
jobs in a private ftrace instance. Run as the desktop user; sudo -n is used
for tracefs only. See README.md for what the numbers do and do not show.
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dc1perf as P  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
EVENTS = ["drm/drm_vblank_event_delivered", "gpu_scheduler/drm_sched_job_run",
          "gpu_scheduler/drm_sched_job_done"]
RAISE_JS = """var s = workspace.stackingOrder;
for (var i = 0; i < s.length; ++i)
  if (s[i].caption === "%s") { s[i].keepAbove = true; workspace.activeWindow = s[i]; }
"""


def drm_clients(uid):
    """Map DRM fdinfo client ids to process names (readable processes only)."""
    names = {}
    for d in glob.glob("/proc/[0-9]*"):
        try:
            if os.stat(d).st_uid != uid:
                continue
            comm = open(f"{d}/comm").read().strip()
            for fi in os.listdir(f"{d}/fdinfo"):
                m = re.search(r"^drm-client-id:\s+(\d+)", open(f"{d}/fdinfo/{fi}").read(), re.M)
                if m:
                    names[m.group(1)] = comm
        except OSError:
            pass
    return names


def wake_screen(env):
    P.qdbus(env, "org.kde.Solid.PowerManagement", "/org/kde/Solid/PowerManagement",
            "org.kde.Solid.PowerManagement.wakeup", check=False)
    for _ in range(30):
        if P.dpms() == "On":
            return
        time.sleep(0.1)
    P.die(f"display did not report DPMS On (dpms={P.dpms()})")


def kwin_markers(env):
    """Let KWin open trace_marker; restore the tracefs modes immediately.

    KWin's process carries supplementary group 0, so the group bits apply.
    """
    t = P.TRACEFS
    was = P.qdbus(env, "org.kde.KWin", "/FTrace", "org.kde.kwin.FTrace.isEnabled") == "true"
    if was:
        return
    dmode, mmode = P.root(f"stat -c %a {t} {t}/trace_marker", capture=True).split()
    restore = f"chmod {dmode} {t}; chmod {mmode} {t}/trace_marker"
    P.on_exit(P.root, restore)
    P.on_exit(P.qdbus, env, "org.kde.KWin", "/FTrace", "org.kde.kwin.FTrace.setEnabled", "false")
    P.root(f"chmod go+x {t}; chmod go+w {t}/trace_marker")
    try:
        P.qdbus(env, "org.kde.KWin", "/FTrace", "org.kde.kwin.FTrace.setEnabled", "true")
    finally:
        P.root(restore)
    if P.qdbus(env, "org.kde.KWin", "/FTrace", "org.kde.kwin.FTrace.isEnabled") != "true":
        P.die("KWin could not open trace_marker")


def analyze(text, t0, t1, crtc, clients):
    flips, run, jobs, begin, paint = [], {}, {}, {}, []
    for comm, pid, ts, ev, rest in P.trace_lines(text):
        if ev == "tracing_mark_write" and t0 <= ts <= t1:
            m = re.match(r"Paint \(\S+\) (begin|end)_ctx=(\d+)", rest)
            if m and m.group(1) == "begin":
                begin[m.group(2)] = ts
            elif m and m.group(2) in begin:
                paint.append((ts - begin.pop(m.group(2))) * 1000)
        elif ev == "drm_vblank_event_delivered":
            if f"crtc={crtc}," in rest and t0 <= ts <= t1:
                flips.append(ts)
        elif ev == "drm_sched_job_run":
            f = re.search(r"fence=(\S+?),", rest)
            ring = re.search(r"ring=([\w-]+)", rest)
            cid = re.search(r"client_id:(\d+)", rest)
            if f and t0 <= ts <= t1:
                run[f.group(1)] = (ts, ring.group(1) if ring else "?", cid.group(1) if cid else "?")
        elif ev == "drm_sched_job_done":
            f = re.search(r"fence=(\S+?)[ ,]", rest)
            if f and f.group(1) in run:
                t, ring, cid = run.pop(f.group(1))
                jobs.setdefault((cid, ring), []).append((ts - t) * 1000)
    iv = [(b - a) * 1000 for a, b in zip(flips, flips[1:])]
    span = flips[-1] - flips[0] if len(flips) > 1 else 0
    print(f"flips n={len(flips)} window_s={t1 - t0:.2f} per_s={len(iv) / span if span else 0:.2f} "
          f"late_gt25ms={sum(x > 25 for x in iv)} late_gt40ms={sum(x > 40 for x in iv)}")
    P.summary("flip_interval_ms", iv)
    for (cid, ring), v in sorted(jobs.items(), key=lambda kv: -len(kv[1]))[:8]:
        P.summary(f"gpu_job_ms client={cid} comm={P.word(clients.get(cid, '?'))} ring={ring}", v)
    return len(flips), paint


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seconds", type=float, default=15, help="measured window (default 15)")
    ap.add_argument("--warmup", type=float, default=1.5, help="seconds ignored after map")
    ap.add_argument("--mode", choices=("small", "full"), default="small")
    ap.add_argument("--layers", type=int, default=1, help="alpha layers in the probe (1-12)")
    ap.add_argument("--no-probe", action="store_true",
                    help="trace current desktop activity instead of the probe window")
    ap.add_argument("--kwin-markers", action="store_true",
                    help="also time KWin Paint markers (see README caveat)")
    ap.add_argument("--crtc", type=int, default=0)
    ap.add_argument("--buffer-kb", type=int, default=2048, help="per-CPU trace buffer")
    ap.add_argument("--save-trace", metavar="FILE", help="keep the raw instance trace")
    a = ap.parse_args()

    P.lock()
    env = P.session_env()
    uid = os.getuid()
    kwin = (P.pids_by_comm("kwin_wayland", uid) or [None])[0]
    if kwin is None:
        P.die("kwin_wayland is not running for this user")
    if P.qdbus(env, "org.freedesktop.ScreenSaver", "/ScreenSaver",
               "org.freedesktop.ScreenSaver.GetActive", check=False) == "true":
        P.die("screen is locked; unlock it so the probe is visible")
    wake_screen(env)
    P.context()
    tag = f"dc1perf-{os.getpid()}"
    if a.kwin_markers:
        kwin_markers(env)
    # copy_trace_marker copies KWin's top-level marker writes into the instance.
    opts = ["copy_trace_marker"] if a.kwin_markers else []
    trace = P.TraceInstance(EVENTS, a.buffer_kb, opts)
    trace.start()

    title = f"dc1-frame-probe-{os.getpid()}"
    if a.no_probe:
        cmd = ["sleep", str(a.seconds + 5)]
    else:
        cmd = ["qml6", os.path.join(HERE, "frame-probe.qml"), "--", f"mode={a.mode}",
               f"layers={a.layers}", f"warmup_ms={int(a.warmup * 1000)}",
               f"run_ms={int(a.seconds * 1000)}", f"title={title}"]
    proc = subprocess.Popen(["kde-inhibit", "--power", "--screenSaver", *cmd], env=env,
                            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                            start_new_session=True)

    def stop_probe():
        if proc.poll() is None:
            os.killpg(proc.pid, 15)
            proc.wait(5)
    P.on_exit(stop_probe)

    result = ""
    if not a.no_probe:
        line = ""
        while "DC1PROBE mapped" not in line:
            line = proc.stderr.readline()
            if not line:
                P.die(f"probe exited before its first frame (rc={proc.wait()})")
        tmp = tempfile.mkdtemp(prefix="dc1perf-")
        P.on_exit(os.rmdir, tmp)
        js = os.path.join(tmp, "raise.js")
        with open(js, "w") as f:
            f.write(RAISE_JS % title)
        P.on_exit(os.remove, js)
        sid = P.qdbus(env, "org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting.loadScript", js, tag)
        P.on_exit(P.qdbus, env, "org.kde.KWin", "/Scripting",
                  "org.kde.kwin.Scripting.unloadScript", tag, check=False)
        P.qdbus(env, "org.kde.KWin", f"/Scripting/Script{sid}", "org.kde.kwin.Script.run")
        time.sleep(a.warmup)

    clients = drm_clients(uid)
    t0, k0, m0 = P.monotonic(), P.proc_cpu_ticks(kwin), P.proc_cpu_ticks(kwin, kwin)
    if a.no_probe:
        time.sleep(a.seconds)
    else:
        for line in proc.stderr:
            if "DC1PROBE result" in line:
                result = line.split("DC1PROBE result", 1)[1].strip()
                break
    t1, k1, m1 = P.monotonic(), P.proc_cpu_ticks(kwin), P.proc_cpu_ticks(kwin, kwin)
    text, lost = trace.stop_and_read()
    if a.save_trace:
        with open(a.save_trace, "w") as f:
            f.write(text)
    print(f"# probe={'none' if a.no_probe else a.mode} layers={a.layers} trace_lost_events={lost}")
    if result:
        print(f"client {result}")
    nflips, paint = analyze(text, t0, t1, a.crtc, clients)
    hz = os.sysconf("SC_CLK_TCK")
    cpu_ms = (k1 - k0) * 1000 / hz
    print(f"kwin_cpu pct_one_cpu={100 * cpu_ms / 1000 / (t1 - t0):.1f} "
          f"main_thread_pct={100 * (m1 - m0) / hz / (t1 - t0):.1f} "
          f"ms_per_flip={cpu_ms / nflips if nflips else 0:.2f}")
    if a.kwin_markers:
        P.summary("kwin_paint_ms", paint)
        if not paint:
            print("# warning: KWin wrote no Paint markers; check the session log for "
                  "'QFile::at: Cannot set file position'", file=sys.stderr)
    if lost:
        print("# warning: trace buffer overran; raise --buffer-kb", file=sys.stderr)


if __name__ == "__main__":
    P.run(main)
