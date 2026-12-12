# DC-1 performance measurements

The current tuning contract, what must not regress and the measured
baseline are in the [performance reference](../../docs/hw/performance.md).

## A/B toolkit

Four Python 3 (stdlib only) tools for before/after comparisons on the
tablet. Run them as the desktop user; they read the session environment
from the running `plasmashell`/`kwin_wayland` and use `sudo -n` only for
tracefs and `drop_caches`. They persist nothing, restore every knob they
touch on exit or Ctrl-C (private ftrace instance removed, KWin script
unloaded, idle inhibit released, own probe process group stopped), and
refuse to run while another holds `/tmp/dc1-perf-tools.lock`
(`DC1_PERF_LOCK` overrides it). Output lines are `metric key=value ...`
with `p50/p95/p99/max/mean`; lines starting with `#` are context. Every
run prints a `context` line (load, max thermal zone, governor, DPMS):
compare only runs whose context matches, and repeat each side at least
three times, interleaved.

```sh
python3 tools/performance/frame-pacing.py --seconds 15            # 400 px window
python3 tools/performance/frame-pacing.py --mode full --layers 12 # fullscreen, 12 alpha layers
python3 tools/performance/frame-pacing.py --no-probe --seconds 10 # trace your own interaction
python3 tools/performance/app-launch.py --runs 5 kcalc           # warm
python3 tools/performance/app-launch.py --runs 3 --cold kcalc    # page cache dropped each run
python3 tools/performance/boot-timeline.py [--services]
python3 tools/performance/idle-sample.py --seconds 30 [--wakeups]
```

`frame-pacing.py` wakes the screen through PowerDevil, holds a power and
screen-saver inhibit with `kde-inhibit` only while
[`frame-probe.qml`](frame-probe.qml) runs, and raises the probe with a
temporary KWin script. A private ftrace instance (mono clock) records
`drm_vblank_event_delivered` for the CRTC and `gpu_scheduler` run/done
events. After the warm-up it reports flips/s, flip interval percentiles,
late flips (>25 ms, one missed 60 Hz vblank; >40 ms), GPU job time per DRM
client (named from `fdinfo`), KWin CPU (% of one CPU, main thread, ms per
flip), and the probe's own swap intervals. Flip events prove that KWin
presented a buffer, not that the panel lit. GPU job time is scheduler
run-to-done on a ring and includes hardware queueing. Without a continuously
animating client, idle gaps count as "late"; read `--no-probe` intervals only
while something animates. `--kwin-markers` turns on KWin's `Paint` ftrace
markers (copied into the instance with `copy_trace_marker`) and restores
tracefs modes at once; KWin's process carries group 0, so the group bits are
the ones opened. With KWin 6.8.4 on Linux 7.4 this is unreliable: one
session recorded markers, but later attempts on the same KWin process got
none. `trace_marker` refuses `lseek`, and KWin's `QFile` logs `QFile::at:
Cannot set file position 0` to the session log for each marker. Treat
`kwin_paint_ms n=0` as "not measured". The warnings also inflate KWin CPU,
so take `kwin_cpu` from a run without `--kwin-markers`.

`app-launch.py` starts the command in its own process group with
`WAYLAND_DEBUG=client` and times the first `wl_registry`, `xdg_toplevel` and
attach and commit on that toplevel's own `wl_surface` (`first_commit`). The
probe follows the xdg-shell role and ignores cursor and child buffers. It then stops
that process group only. Warm mode discards one untimed launch first. The
mark is a client commit, not composition or a lit panel, and the protocol
logging itself slows launch slightly, so compare like with like. Single
instance apps that hand off over D-Bus to a running copy report `failed`;
anything they spawn outside the process group is not stopped. `--cold`
drops the page cache for the whole system, which disturbs other work.

`boot-timeline.py` reads the current boot only: `dmesg` markers (longest
silence before `/init`, `/init`, `switch_root`, root remount, panfrost,
mediatek-drm, first frame on glass from the `MT6789 handoff complete`
message), `/proc` start times of still-running daemons, and OpenRC `started`
markers. Those markers are wall-clock mtimes, shifted by the post-boot clock
step as bounded by their daemons' start times (`openrc_shift`). A daemon
restarted after boot is printed as `restarted_event`, and that session
start is shown relative to `sddm`. It cannot see processes that have exited,
and it has no marker for "plasmashell ready".

`idle-sample.py` diffs `/proc/*/task/*` CPU ticks and context switches plus
`/proc/interrupts` over the window, excluding its own process tree.
Processes that exited during the window are only in
`unattributed_pct_one_cpu`. `--wakeups` counts `sched_wakeup` by wakee and
waker, and hrtimer/timer expiries by function. The trace is read once the
window ends, so the reader does not wake itself; `lost_events>0` means raise
`--buffer-kb`. Wakee names are truncated to 15 characters by the kernel.
A sample shows what ran, not why; it does not measure power.

## GPU completion probe

`gpu-frame.c` measures completion of eight alpha-blended, fullscreen quads
in a 1200×1600 RGBA offscreen framebuffer. It uses GLES2 and surfaceless EGL,
does not open a window, and does not change clocks, display settings, or power
management. Run as the desktop user with access to the render node.

Build with the installed C compiler and EGL/GLES development packages:

```sh
cc -O2 -Wall -Wextra -Werror -o /tmp/dc1-gpu-frame \
  tools/performance/gpu-frame.c $(pkg-config --cflags --libs egl glesv2)
/tmp/dc1-gpu-frame 120 0
/tmp/dc1-gpu-frame 120 20
/tmp/dc1-gpu-frame 60 100
```

Arguments are sample count (1–1000, default 60) and idle milliseconds between
samples (0–1000, default 100). Ten untimed frames warm the shader cache first.
Each sample clears the framebuffer, draws eight layers, and waits with
`glFinish()`. The clock includes CPU submission, scheduling, GPU wake and
rendering, and completion wait. A final pixel readback checks that drawing
actually happened. GL/EGL failures and invalid arguments fail the run.

Use all three modes: continuous rendering exercises sustained throughput;
20 ms gaps exercise intermittent work below the shipped 50 ms autosuspend
delay; 100 ms gaps give the GPU a chance to suspend. Other desktop activity
can keep it awake, so a gap alone does not prove a suspend/resume transition.
Check `renderer` for Mali/Panfrost: software-rendered results are not GPU
measurements. Compare the complete p50/p95/maximum results across repeated
runs, keeping desktop activity and thermals comparable. Run CPU loads and
builds separately from GPU measurements.

This is **not** a compositor, input-latency, presentation, display-liveness,
or FPS test. It does not model texture sampling, fractional scaling, damage,
rotation, or scanout. A fast result cannot prove a smooth desktop or lit glass.

## Frequency comparisons

Read the actual persisted choice before testing. Package updates preserve
it, even when it is below the current shipped default:

```sh
/usr/libexec/dc1-gpu-freq status
cat /var/lib/dc1/gpu-freq.conf
```

Use Settings → GPU or the existing polkit helper to select a preset:

```sh
pkexec /usr/libexec/dc1-gpu-freq set 812000000 1100000000
```

This command changes and **persists** the floor/ceiling. Record the old pair
and restore it with `set OLD_MIN OLD_MAX` when an experiment finishes unless
the new choice is intended to remain. Keep `dc1-gpu-freq` as the single writer.
A floor comparison with the same 1.1 GHz ceiling allows the governor to boost;
it is not a fixed-clock comparison. Thermal cooling remains in control.

For long-tail stalls, sample the GPU's
`/sys/devices/platform/soc/13000000.gpu/power/runtime_status` alongside the
probe process's `/proc/PID/wchan` (when permitted). A completion wait that
coincides with `resuming` is evidence to investigate runtime PM, not proof
of a particular faulty driver function. Keep tracing and power-domain changes
for a separately controlled hardware session.

## CPU and display context

Run `python3 tools/performance/timer-wake.py` before and after a kernel
timer change. It measures 100 actual sleeps each at requested 20, 200, and
1000 µs and reports median/p95/maximum latency, clock resolution, and the
process's timer slack. It does not change scheduling or timer slack. Expect
some slack and scheduler overhead; compare runs without concurrent builds.
A nanosecond timestamp API alone does not establish nanosecond wake
precision. The kernel keeps high-resolution timers and `HZ=250`, and is
tickless when idle (`NO_HZ_IDLE`, TEO governor); see the
[performance reference](../../docs/hw/performance.md#kernel).

Read each `/sys/devices/system/cpu/cpufreq/policy*/` directory's
`scaling_governor`, `scaling_min_freq`, `scaling_max_freq`,
`scaling_cur_freq` and `stats/time_in_state`. Idle clocks alone do not show
a performance limit; verify that each cluster reaches its ceiling under a
short load. Utilization clamps change where and how fast a task runs, so
record them before comparing compositor or launch numbers:

```sh
grep uclamp /proc/$(pgrep -x kwin_wayland)/sched   # KWin floor: uclamp.min 384
```

Read the output configuration without changing it, from the desktop
session (`WAYLAND_DISPLAY` set):

```sh
kscreen-doctor -o
```

The advertised refresh rate is not measured presentation cadence; use
`frame-pacing.py` for that. Preserve the
[display invariants](../../docs/hw/display.md) before changing refresh,
rotation, or compositor policy.

## WebGPU execution check

Serve the standalone [WebGPU check](webgpu-smoke.html) on loopback, then open
it in a fresh Chromium process with the device's WebGPU configuration:

```sh
python3 -m http.server 18765 --bind 127.0.0.1 --directory tools/performance
```

Open `http://localhost:18765/webgpu-smoke.html`. WebGPU requires a secure
context; a plain HTTP LAN address does not qualify. The page must report PASS:
it requests the default adapter, compiles WGSL, checks 64 compute results and
all 16 rendered pixels, then submits a WebGPU canvas and waits for completion.
Validation errors fail the check. Stop the server with Ctrl-C when finished.

For a hardware result, also check `chrome://gpu` for Mali/Panfrost and reject
a fallback adapter. A PASS with `coreFeature: false` verifies compatibility
mode, not the full core feature set. This check does not measure performance
or establish that the panel displayed the canvas. The supported launch
settings and limitations are in the [desktop guide](../../docs/gnome.md#chromium-webgpu).

## Chromium flag comparison

`chromium-bench.py` (stdlib only, shares the toolkit lock) launches a
throwaway Chromium profile over the DevTools protocol on a pipe, so no debug
port is opened. It serves generated pages on an ephemeral 127.0.0.1 port. It
prepends the flags that Alpine's launcher builds from `/etc/chromium/*.conf`
(`--no-system-flags` skips them) and appends anything after `--`:

```sh
python3 tools/performance/chromium-bench.py
python3 tools/performance/chromium-bench.py -- --enable-zero-copy
python3 tools/performance/chromium-bench.py --wayland --screenshots /tmp/cb
```

It prints the `chrome://gpu` feature status, renderer, and GL implementation
(`gpu ...`). It then reports heavy-page `load_ms` and `fcp_ms` with the cache
disabled, two 8000 px wheel-scroll gestures (`scroll_frame_ms`
requestAnimationFrame intervals and frames over 25 ms), and four
fixed-complexity 2D canvas scenes (`paths` and `images`). Each scene reports
fps and CPU per Chromium process type. `--screenshots` saves the loaded pages
for pixel comparison between flag sets.

The default is headless at the panel's portrait CSS size and 1.4 scale.
Raster, canvas and composition run on Panfrost, but KWin presentation and
input are not measured. The session's Wayland socket is still required;
without it ANGLE's EGL falls back to X11 and the GPU process exits.
`--wayland` opens a real window and refuses to run with DPMS off, because KWin
sends no frame callbacks then. Use `--wayland` for the final check. Windows
show on the owner's screen; the tool stops only its own process group. Do
not trust an unrepeated run.
