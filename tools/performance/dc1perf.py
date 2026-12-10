"""Shared helpers for the DC-1 measurement tools in this directory.

Every tool restores what it touches: cleanups registered with `on_exit()` run
in reverse order on normal exit, errors, SIGINT, SIGTERM and SIGHUP. Root
access goes through `sudo -n` one shell snippet at a time; nothing here is
persistent. Output lines are `metric key=value ...` so they can be grepped
or split without a parser; lines starting with `#` are human context.
"""

import fcntl
import glob
import os
import signal
import subprocess
import sys
import time

TRACEFS = "/sys/kernel/tracing"
LOCK = os.environ.get("DC1_PERF_LOCK", "/tmp/dc1-perf-tools.lock")
_cleanups = []


def die(msg, code=1):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(code)


def on_exit(fn, *args, **kwargs):
    _cleanups.append((fn, args, kwargs))


def _signal(signum, _frame):
    raise SystemExit(128 + signum)


def run(main):
    """Run main() with signal-safe, reverse-order cleanup."""
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _signal)
    try:
        main()
    finally:
        # A second signal must not abort the restore half-way.
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        while _cleanups:
            fn, args, kwargs = _cleanups.pop()
            try:
                fn(*args, **kwargs)
            except Exception as exc:  # keep restoring the rest
                print(f"warning: cleanup {fn.__name__} failed: {exc}", file=sys.stderr)


def lock():
    """Refuse to run beside another instance of any tool sharing the lock."""
    fd = os.open(LOCK, os.O_RDWR | os.O_CREAT, 0o666)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        die(f"another measurement holds {LOCK}; refusing to run", 75)
    on_exit(os.close, fd)


def root(script, capture=False):
    """Run a shell snippet as root (sudo -n; never prompts)."""
    cmd = ["sh", "-c", script] if os.geteuid() == 0 else ["sudo", "-n", "sh", "-c", script]
    res = subprocess.run(cmd, stdout=subprocess.PIPE if capture else None, text=True,
                         errors="replace")
    if res.returncode:
        raise RuntimeError(f"root command failed ({res.returncode}): {script[:120]}")
    return res.stdout if capture else None


def pct(values, p):
    v = sorted(values)
    return v[min(len(v) - 1, int(len(v) * p))]


def summary(name, values, unit_fmt="{:.2f}"):
    """Print `name n= p50= p95= p99= max= mean=`; n=0 when empty."""
    if not values:
        print(f"{name} n=0")
        return
    f = unit_fmt.format
    print(f"{name} n={len(values)} p50={f(pct(values, .5))} p95={f(pct(values, .95))} "
          f"p99={f(pct(values, .99))} max={f(max(values))} "
          f"mean={f(sum(values) / len(values))}")


def word(text):
    """Make a value safe for `key=value` output."""
    return "_".join(str(text).split()) or "?"


def pids_by_comm(comm, uid=None):
    out = []
    for d in glob.glob("/proc/[0-9]*"):
        try:
            if open(f"{d}/comm").read().strip() != comm:
                continue
            if uid is not None and os.stat(d).st_uid != uid:
                continue
            out.append(int(d[6:]))
        except OSError:
            pass
    return sorted(out)


def proc_cpu_ticks(pid, tid=None):
    path = f"/proc/{pid}/task/{tid}/stat" if tid else f"/proc/{pid}/stat"
    fields = open(path).read().rsplit(")", 1)[1].split()
    return int(fields[11]) + int(fields[12])


def read_environ(pid):
    raw = open(f"/proc/{pid}/environ", "rb").read().split(b"\0")
    return dict(x.decode(errors="replace").split("=", 1) for x in raw if b"=" in x)


def session_env():
    """Environment of the caller's running Plasma session (never hardcoded)."""
    uid = os.getuid()
    if uid == 0:
        die("run as the desktop user, not root (sudo -n is used where needed)")
    for comm in ("plasmashell", "kwin_wayland"):
        for pid in pids_by_comm(comm, uid):
            try:
                env = read_environ(pid)
            except OSError:
                continue
            if "DBUS_SESSION_BUS_ADDRESS" not in env:
                continue
            run_dir = env.get("XDG_RUNTIME_DIR", f"/run/user/{uid}")
            if "WAYLAND_DISPLAY" not in env:
                socks = sorted(s for s in glob.glob(f"{run_dir}/wayland-*")
                               if not s.endswith(".lock"))
                if socks:
                    env["WAYLAND_DISPLAY"] = os.path.basename(socks[0])
            env.setdefault("QT_QPA_PLATFORM", "wayland")
            env["PATH"] = os.environ.get("PATH", env.get("PATH", "/usr/bin:/bin"))
            return env
    die("no plasmashell/kwin_wayland session owned by this user")


def qdbus(env, *args, check=True):
    res = subprocess.run(["qdbus6", *args], env=env, capture_output=True, text=True)
    if check and res.returncode:
        raise RuntimeError(f"qdbus6 {' '.join(args)}: {res.stderr.strip()}")
    return res.stdout.strip()


def dpms():
    for path in sorted(glob.glob("/sys/class/drm/card*-DSI-*/dpms")):
        return open(path).read().strip()
    return "unknown"


def context():
    """One line of conditions that make runs (in)comparable."""
    temps = []
    for z in glob.glob("/sys/class/thermal/thermal_zone*/temp"):
        try:
            temps.append(int(open(z).read()))
        except (OSError, ValueError):
            pass
    gov = set()
    for g in glob.glob("/sys/devices/system/cpu/cpufreq/policy*/scaling_governor"):
        gov.add(open(g).read().strip())
    load = open("/proc/loadavg").read().split()[:3]
    print(f"context kernel={os.uname().release} loadavg={','.join(load)} "
          f"max_temp_c={max(temps) / 1000 if temps else 'na'} "
          f"governors={','.join(sorted(gov)) or 'na'} dpms={dpms()}")


class TraceInstance:
    """A private ftrace instance (mono clock) removed on exit."""

    def __init__(self, events, buffer_kb=2048, options=()):
        self.path = f"{TRACEFS}/instances/dc1perf-{os.getpid()}"
        self.events = events
        self.options = options
        self.buffer_kb = int(buffer_kb)

    def start(self):
        p = self.path
        on_exit(self.remove)
        enable = "; ".join([f"echo 1 > {p}/events/{e}/enable" for e in self.events] +
                           [f"echo 1 > {p}/options/{o}" for o in self.options])
        root(f"set -e; mkdir {p}; echo {self.buffer_kb} > {p}/buffer_size_kb; "
             f"echo mono > {p}/trace_clock; {enable}; echo 1 > {p}/tracing_on")

    def stop_and_read(self):
        p = self.path
        text = root(f"echo 0 > {p}/tracing_on; cat {p}/trace", capture=True)
        stats = root(f"cat {p}/per_cpu/cpu*/stats", capture=True)
        lost = sum(int(l.split()[1]) for l in stats.splitlines() if l.startswith("overrun:"))
        return text, lost

    def remove(self):
        p = self.path
        root(f"if [ -d {p} ]; then echo 0 > {p}/tracing_on; echo 0 > {p}/events/enable; "
             f"rmdir {p}; fi")


def trace_lines(text):
    """Yield (comm, pid, ts, event, rest) from ftrace text output."""
    for line in text.splitlines():
        if line.startswith("#"):
            continue
        head, sep, rest = line.partition(": ")
        if not sep:
            continue
        event, sep, rest = rest.partition(": ")
        parts = head.rsplit(None, 3)
        if len(parts) < 4:
            continue
        task, ts = parts[0], parts[3]
        comm, _, pid = task.strip().rpartition("-")
        try:
            yield comm, int(pid), float(ts), event, rest
        except ValueError:
            continue


def monotonic():
    return time.clock_gettime(time.CLOCK_MONOTONIC)
