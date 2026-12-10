#!/usr/bin/env python3
"""Print the current boot's timeline from dmesg, /proc start times and OpenRC.

Read-only: needs no lock or root (uses `sudo -n dmesg` only when dmesg is
restricted). Times are seconds since kernel start. Process start times exist
only for processes that are still running, so a restarted service reports
its restart, which is flagged and kept out of the boot summary; the start of
that restarted session is then printed relative to sddm. OpenRC `started`
markers are wall-clock mtimes, shifted by the post-boot clock step that
running daemons bound. --services lists every marker, not just the first
and last.
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dc1perf as P  # noqa: E402

# (key, regex on the dmesg message); the first match wins.
KERNEL_MARKS = [
    ("kernel_free_initmem", r"Freeing unused kernel memory"),
    ("initramfs_run_init", r"Run /init as init process"),
    ("root_fsck_done", r"e2fsck clean|e2fsck"),
    ("switch_root", r"switching root"),
    ("root_remount", r"EXT4-fs \(\S+\): re-mounted"),
    ("panfrost_probe", r"panfrost \S+: .*(mali|Mali|features)"),
    ("mediatek_drm_bound", r"mediatek-drm \S+: bound"),
    ("wlan_associated", r"wlan\d: associated"),
    ("first_frame_on_glass", r"MT6789 handoff complete"),
]
# (key, comm, argv substring or None); earliest still-running match.
PROCS = [
    ("udevd", "udevd", None),
    ("dbus_system", "dbus-daemon", "--system"),
    ("networkmanager", "NetworkManager", None),
    ("elogind", "elogind", None),
    ("sddm", "sddm", None),
    ("getty", "getty", None),
    ("kwin_wayland", "kwin_wayland", None),
    ("ksmserver", "ksmserver", None),
    ("plasmashell", "plasmashell", None),
    ("powerdevil", "org_kde_powerde", None),
]
SESSION = ("sddm", "kwin_wayland", "ksmserver", "plasmashell", "powerdevil")


def dmesg():
    for cmd in (["dmesg"], ["sudo", "-n", "dmesg"]):
        res = subprocess.run(cmd, capture_output=True, text=True, errors="replace")
        if res.returncode == 0 and res.stdout:
            return res.stdout
    P.die("cannot read dmesg")


def kernel_marks(text):
    out, prev, gap = {}, 0.0, (0.0, 0.0, "")
    for line in text.splitlines():
        m = re.match(r"\[\s*(\d+\.\d+)\]\s?(.*)", line)
        if not m:
            continue
        ts, msg = float(m.group(1)), m.group(2)
        # Longest silence before /init: a synchronous probe or firmware wait.
        if "initramfs_run_init" not in out and ts - prev > gap[1] - gap[0]:
            gap = (prev, ts, msg[:60])
        prev = ts
        for key, rx in KERNEL_MARKS:
            if key not in out and re.search(rx, msg):
                out[key] = ts
    return out, gap


def proc_starts():
    hz = os.sysconf("SC_CLK_TCK")
    found = {}
    for d in glob.glob("/proc/[0-9]*"):
        try:
            comm = open(f"{d}/comm").read().strip()
            args = open(f"{d}/cmdline", "rb").read().replace(b"\0", b" ").decode(errors="replace")
            start = int(open(f"{d}/stat").read().rsplit(")", 1)[1].split()[19]) / hz
        except (OSError, IndexError, ValueError):
            continue
        for key, want, arg in PROCS:
            if comm == want and (arg is None or arg in args):
                if key not in found or start < found[key]:
                    found[key] = start
    return found


# OpenRC service -> PROCS key of the daemon it starts (clock calibration).
ANCHORS = {"udev": "udevd", "dbus": "dbus_system", "networkmanager": "networkmanager",
           "elogind": "elogind"}


def openrc_marks(procs):
    """OpenRC started markers (wall-clock mtimes) shifted onto uptime.

    The wall clock is stepped after boot (RTC/NTP), so a marker can appear
    before its own daemon. A marker is written after the daemon starts, so
    the largest (daemon start - marker) over the anchors bounds the step.
    """
    boot_epoch = time.time() - float(open("/proc/uptime").read().split()[0])
    out = {}
    for path in glob.glob("/run/openrc/started/*"):
        try:
            out[os.path.basename(path)] = os.lstat(path).st_mtime - boot_epoch
        except OSError:
            pass
    shift = max([0.0] + [procs[k] - out[s] for s, k in ANCHORS.items()
                         if s in out and k in procs])
    return sorted((t + shift, name) for name, t in out.items()), shift


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--services", action="store_true", help="list every OpenRC marker")
    services = ap.parse_args().services
    uptime = float(open("/proc/uptime").read().split()[0])
    kmarks, gap = kernel_marks(dmesg())
    procs = proc_starts()
    rows = [(t, k, "dmesg") for k, t in kmarks.items()]
    rows.append((gap[0], f"longest_silence_before_init dur_s={gap[1] - gap[0]:.3f} "
                         f"until={P.word(gap[2])}", "dmesg"))
    first_frame = kmarks.get("first_frame_on_glass", 60.0)
    restarted = {}
    for key, t in procs.items():
        # Session processes started long after the first frame are restarts.
        if t > first_frame + 60:
            restarted[key] = t
        else:
            rows.append((t, key, "proc"))
    rc, shift = openrc_marks({k: v for k, v in procs.items() if k not in restarted})
    rc = [x for x in rc if x[0] < first_frame + 60]
    if not services and rc:
        rc = [rc[0], rc[-1]]
    for t, name in rc:
        rows.append((t, f"openrc_started service={name}", f"openrc_shift={shift:.2f}"))
    print(f"# uptime_s={uptime:.0f}; times are seconds since kernel start")
    for t, key, src in sorted(rows):
        print(f"boot_event t_s={t:.3f} event={key} source={src}")
    for key, t in sorted(restarted.items(), key=lambda kv: kv[1]):
        print(f"restarted_event t_s={t:.3f} event={key} source=proc")
    if "sddm" in restarted:
        base = restarted["sddm"]
        rel = sorted((restarted[k] - base, k) for k in SESSION if k in restarted)
        for dt, key in rel:
            if 0 <= dt < 60:
                print(f"session_event rel_sddm_s={dt:.3f} event={key}")
    s = {k: v for k, v in kmarks.items()}
    s.update({k: v for k, v in procs.items() if k not in restarted})
    fields = [(k, s.get(k)) for k in ("initramfs_run_init", "switch_root", "sddm",
                                      "kwin_wayland", "first_frame_on_glass", "plasmashell")]
    print("boot_summary " + " ".join(f"{k}_s={v:.2f}" if v is not None else f"{k}_s=na"
                                     for k, v in fields))


if __name__ == "__main__":
    P.run(main)
