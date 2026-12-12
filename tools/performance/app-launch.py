#!/usr/bin/env python3
"""Time an app's start to its first committed Wayland buffer.

Each run starts COMMAND in its own process group with WAYLAND_DEBUG=client and
the running Plasma session's environment, timestamps the first wl_registry,
xdg_toplevel and attach+commit on its wl_surface, then terminates only that
process group. --cold drops the page cache (sync; drop_caches=3, via sudo -n)
before every run. Run as the desktop user.
"""

import argparse
import os
import re
import select
import signal
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dc1perf as P  # noqa: E402

XDG_SURFACE = re.compile(rb"-> xdg_wm_base[#@]\d+\.get_xdg_surface\(new id xdg_surface[#@](\d+), wl_surface[#@](\d+)\)")
TOPLEVEL = re.compile(rb"-> xdg_surface[#@](\d+)\.get_toplevel\(new id xdg_toplevel[#@](\d+)\)")
SURFACE = re.compile(rb"-> wl_surface[#@](\d+)\.(attach|commit|destroy)\((.*)\)")
DESTROY = re.compile(rb"-> xdg_(surface|toplevel)[#@](\d+)\.destroy\(")


class LaunchTrace:
    """Follow xdg-shell roles so cursor or subsurface commits cannot win."""

    def __init__(self):
        self.marks = {}
        self.surfaces = {}
        self.toplevels = {}
        self.attached = set()

    def feed(self, line, now):
        if b"->" not in line:
            return
        if b"get_registry" in line:
            self.marks.setdefault("registry", now)
        if match := XDG_SURFACE.search(line):
            self.surfaces[match[1]] = match[2]
        elif match := TOPLEVEL.search(line):
            if match[1] in self.surfaces:
                self.toplevels[match[2]] = self.surfaces[match[1]]
                self.marks.setdefault("toplevel", now)
        elif match := DESTROY.search(line):
            objects = self.surfaces if match[1] == b"surface" else self.toplevels
            self.attached.discard(objects.pop(match[2], None))
        elif match := SURFACE.search(line):
            sid, event, args = match.groups()
            if sid not in self.toplevels.values():
                return
            if event == b"attach" and args.startswith((b"wl_buffer#", b"wl_buffer@")):
                self.attached.add(sid)
            elif event == b"commit" and sid in self.attached:
                self.marks.setdefault("first_commit", now)
            else:
                self.attached.discard(sid)
                if event == b"destroy":
                    self.toplevels = {k: v for k, v in self.toplevels.items() if v != sid}


def stop(proc):
    if proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(3)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        except ProcessLookupError:
            pass


def launch(cmd, env, timeout):
    """Return {mark: seconds} for one launch; the process group is stopped."""
    t0 = time.monotonic()
    proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                            start_new_session=True)
    P.on_exit(stop, proc)
    trace = LaunchTrace()
    marks, buf = trace.marks, b""
    fd = proc.stderr.fileno()
    try:
        while "first_commit" not in marks and time.monotonic() - t0 < timeout:
            if not select.select([fd], [], [], 0.2)[0]:
                if proc.poll() is not None:
                    break
                continue
            data = os.read(fd, 65536)
            if not data:
                break
            now = time.monotonic() - t0
            *lines, buf = (buf + data).split(b"\n")
            for line in lines:
                trace.feed(line, now)
                if "first_commit" in marks:
                    break
    finally:
        stop(proc)
        proc.stderr.close()
    if "first_commit" not in marks:
        marks["failed"] = proc.returncode
    return marks


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--cold", action="store_true", help="drop the page cache before each run")
    ap.add_argument("--no-warmup", action="store_true",
                    help="warm mode: do not discard an untimed first launch")
    ap.add_argument("--timeout", type=float, default=30)
    ap.add_argument("--settle", type=float, default=2, help="idle seconds between runs")
    ap.add_argument("command", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    if a.command[:1] == ["--"]:
        a.command = a.command[1:]
    if not a.command:
        ap.error("missing COMMAND")

    P.lock()
    env = dict(P.session_env(), WAYLAND_DEBUG="client")
    P.context()
    name = P.word(os.path.basename(a.command[0]))
    if not a.cold and not a.no_warmup:
        launch(a.command, env, a.timeout)
        time.sleep(a.settle)
    results = {"registry": [], "toplevel": [], "first_commit": []}
    failures = 0
    for i in range(a.runs):
        if a.cold:
            P.root("sync; echo 3 > /proc/sys/vm/drop_caches")
            time.sleep(1)
        marks = launch(a.command, env, a.timeout)
        print(f"run app={name} i={i} cache={'cold' if a.cold else 'warm'} " +
              " ".join(f"{k}_ms={v * 1000:.0f}" if k != "failed" else f"failed_rc={v}"
                       for k, v in marks.items()))
        if "failed" in marks:
            failures += 1
        for k in results:
            if k in marks:
                results[k].append(marks[k] * 1000)
        time.sleep(a.settle)
    for k, v in results.items():
        P.summary(f"launch_ms app={name} cache={'cold' if a.cold else 'warm'} mark={k}", v,
                  "{:.0f}")
    if failures:
        print(f"# warning: {failures} run(s) never committed a toplevel buffer (single-instance "
              "app already running, or a launcher that hands off to another process?)",
              file=sys.stderr)


if __name__ == "__main__":
    P.run(main)
