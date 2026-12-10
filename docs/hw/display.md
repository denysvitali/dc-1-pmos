# Display, GPU, and frontlight — measurement record

Deep-dive for the status-table rows *Display*, *GPU*, and *Frontlight* in
[README.md](../../README.md#hardware-support-at-a-glance). This page holds the measurement history and
the invariants future changes must preserve; the table holds the current
verdict. Newest facts last inside each section.

## Panel and the DSI pipeline

DSI panel; Wayland sessions (Sway, GNOME) run. Blank/unblank: a DPMS off
stops the pipeline at the proven boundary and a DPMS on replays the handoff
(`production power sequence complete` → `first DSI frame complete`) in
~0.6 s. That log sequence was read as proof on 2026-08-16 and **was not** —
it printed identically while the glass stayed blank white. Root-caused
2026-08-24: `mtk_mipi_tx_pll_prepare()` **set** `DSI_SW_CTL_EN` on every
MIPI-TX lane. That bit parks a lane under software control and disconnects
its pad from the DSI controller, so it is the power-*off* semantic —
`phy-mtk-mipi-dsi-mt8183.c`, same IP block, clears it at power-on and sets
it at power-off. Boot never exercised the bug: LK hands Linux an
already-running PLL, so `prepare()` takes its `RG_DSI_PLL_EN` early return
and never reaches the gate writes, meaning the kernel's own cold path had
never once lit this panel. Any DPMS off/on cycle ran it, killed the lanes,
and transmitted the panel's DCS init sequence into the void, leaving the
panel asleep behind a lit backlight — a uniformly white normally-white LCD,
with every log reporting a clean power-on. The driver also wrote D2 twice
instead of touching the real D3 block at `0x0544`, harmless only while the
sense was inverted. Fixed in kernel `2466a7f6` (linux pkgrel=37), first
confirmed in place through `/dev/mem` pokes, then **hardware-verified on
the booted r37 kernel 2026-08-24**: two full DPMS off/on cycles through the
untouched driver paths — unprepare parks all five lanes (including D3 at
`0x0544`), prepare clears them, and the panel comes back every time with TE
at ~230 edges/2 s, DCS `0x0a` reading `0x9c`, and DSI error count 0 at the
driver's own 772.5 Mbps. The power key now blanks and wakes reliably.

### Ground truth for display work

**Kernel logs do not prove the panel is lit.** The only trustworthy
liveness signals are:

- the **TE line on GPIO83** — `gpiomon -c gpiochip0 83`, ~200 edges/2 s
  when the panel TCON runs, 0 when it does not; and
- a **DCS read of `0x0a`**, where `0x9c` =
  booster|sleep-out|normal|display-on.

Short DCS writes complete host-side without a panel ACK, so the whole
pipeline can report a clean power-on while the glass is uniformly white
(the resting state of this normally-white LCD with the backlight on and no
drive). Verify display work against TE/DCS, never against dmesg. A DCS
read that times out latches the DSI handoff state machine into its failed
phase, and the pipeline then refuses every re-enable until reboot — only
probe a state you are willing to lose.

`DSI_SW_CTL_EN` in MIPI-TX must be **clear** while the link is running.
All five lanes matter — D0/D1/D2/CK and the real D3 block at `0x0544`. LK
leaves the PLL running, so `mtk_mipi_tx_pll_prepare()` early-returns on
boot and its cold path is exercised only by a DPMS off/on cycle; a bug
living there is invisible until something relights the panel.

The full mode is correct as shipped: the bezel overlaps the outer ~10
device px of the 1200×1600 panel on every edge and the lit area's corners
are rounded (~30-40 px radius; measured 2026-08-25 with on-glass
calibration rulers). Do **not** shrink the DSI timings to compensate.
Edge-flush UI is handled by the `dc1-safe-area` shell extension in the
device package; other shipped UI should keep a >=12 device px margin
(~40 px in corners).

A second `1200x1600@120` DSC mode is exposed by linux r45 at the same
261267 kHz line rate as the boot-proven 60 Hz mode (`vtotal` 1662). 60 Hz
stays preferred. linux r44 advertised that mode with `.clock = 406993` /
`vtotal` 1610, so GNOME listed 192.97 Hz; selecting it flickered on hardware
(TE tracked ~124 Hz, DSI HS stayed 672 Mbps). Validate any mode experiment
with TE frequency and a DCS status read rather than kernel logs or DPMS state.

The 120 Hz mode is a tight video-mode timing, not a free smoothness upgrade.
Kernel `drmWaitVBlank` on the live CRTC is **118.4 Hz**, not 120.0 (same
261267 kHz nominal clock; ~1.4 % slow on the wire), and vblank is only 62
lines / **0.31 ms**. MTK OVL planes expose `rotate-0` / `rotate-180` /
reflect, never 90°, so landscape (`dc1-orientation` transform 1/3) is a
GPU offscreen blit on every frame. A 2026-08-27 compositor pass with
`es2gears_wayland` in the user's landscape + 1.25-scale 120 Hz session:
pinning Mali at 1.1 GHz did not take it from ~105 FPS to 120 (fill-rate is
not the limiter; the extra blit is bandwidth/stride-bound). After warmup
the same path can lock to the real 118.4 Hz vblank (~117 FPS). Window
dragging is worse than gears. The CRTC itself never skips: `drmWaitVBlank`
stays 8448 µs / missed_seq=0 during a 900×600 fast drag, so dropped frames
are mutter missing the 0.31 ms deadline and scanning the previous FB.
A Wayland present probe in the same 1.25-scale 120 Hz landscape session
(GPU floor 812 MHz, `kms-modifiers` on) held 118 Hz idle, ~112 Hz dragging
a 64×64 window by 1 px/frame, ~94 Hz dragging that tiny window by 160
px/frame, and ~78 Hz dragging a 900×600 window by 160 px/frame. Pinning
Mali at 1.1 GHz did not recover tiny-fast (~110 Hz either way) and only
partly helped large-fast (78→88). Forcing transform 0 (hardware rotate-0,
`dc1-orientation` stopped) also left tiny-fast ~105 Hz while large-fast
rose 78→96, so the 90° blit is an extra tax on large damage, not the
tiny-fast limiter. Tiny-fast misses are compositor damage plus the
landscape blit, not Mali clock: at 60 Hz with moves paced to 60 Hz,
tiny-fast still lands ~53 Hz and large-fast ~43 Hz with gnome-shell at
only ~20% CPU. Disabling GNOME animations does not recover 120 Hz drag.
Flood-moving via Xwayland pegs gnome-shell at ~84–98% CPU and still
cannot lock 118 Hz. Portrait hardware 180° skips the extra 90° pass.
Device r84 enables mutter `kms-modifiers` so Panfrost can use tiled
intermediates for that blit.

The frontlight is not the panel's DRM backlight — our mainline DT has no
panel node, so DRM exposes no `panel orientation` property and no backlight
phandle — so `dc1-screen-backlight` mirrors the connector's DPMS state onto
both RT4539 `bl_power` files; without it a blanked panel stays evenly lit
and reads as a wedged display. The helper polls every 500 ms (DRM supplies
no DPMS uevent, and GNOME-only D-Bus notifications would lose sway
support): any successfully read `On` wins, any other complete line votes
off, missing/unreadable/partial reads do not vote, an all-unknown poll
leaves the lights untouched, and writes land only on observed state changes
so `brightness` survives blanking. Since device r123 it is a compiled C
helper (`dc1-screen-backlight.c`) that waits on a monotonic clock instead
of the shell loop's twice-per-second `sleep` child — that removes recurring
process creation, not the polling wakeups, and no battery-life change has
been measured. Both service managers still call `--restore` on stop.
Fake-sysfs contract tests for the helper live in
`installer/tests/test-dc1-screen-backlight.py` and cover blanking, restoration,
unknown connector states and preservation of brightness.

## GPU

Mali-G57 MC2 via Panfrost, **now native on the mainline DT** (verified
2026-08-19): kernel `981870b` enables the dtsi `gpu` node at the proven
390 MHz / 850 mV point, panfrost binds at t=6.8 s from cold boot with no
overlay and no probe poke, `renderD128` exists before the session starts,
and gnome-shell logs `Created gbm renderer` (no llvmpipe). GPU devfreq
cooling now binds through the LVTS ts3-0 map since kernel `0f6e730c92d6`
(2026-08-20), live-verified 2026-08-22 — see
[thermal.md](thermal.md). `dc1-gpu` used to report failure while the GPU worked anyway:
applying the runtime overlay only edits the live tree, and the platform
device for the newly-enabled `mali` node is registered after that, so the
`drivers_probe` poke issued straight after `modprobe` hit an empty
platform bus and got `ENODEV` (measured 2026-08-17 at t=4.98 s; panfrost
then bound at t=15.17 s off the kernel's own deferred-probe timeout). A
red unit costs the ordering guarantee that gdm → mutter starts with a
render node, so the poke is now retried until `renderD128` appears.
Panfrost's old `Failed to register cooling device` log dates from when
there was no thermal zone to bind to; the 2026-08-20 LVTS trips/maps fixed
it (devfreq cooler live 2026-08-22) — see [thermal.md](thermal.md).

simple_ondemand always wakes the GPU at `min_freq`, so the floor is the
first-frame smoothness knob. The hardware minimum is 390 MHz; a 545 MHz
floor (third of 36 OPPs, 20 ms poll) was the 2026-08-25 default and still
janked some compositor animations. Device r82 shipped 700 MHz. Device
pkgrel ≥ 83 ships **812 MHz Super smooth** as the default after a
2026-08-27 fill-rate measurement: eight blended 1200×1600 quads, pinned
clock, median 10.6 / 7.6 / 6.0 / 5.2 / 3.9 ms at 390 / 545 / 700 / 812 /
1100 MHz. 812 MHz leaves ~11 ms of a 60 Hz frame for the rest of mutter;
700 MHz remains a named Smooth preset. GNOME Settings → GPU
(`dc1-gpu-settings`) is the experiment UI: Power saver 390, Balanced 545,
Smooth 700, Super smooth 812, Performance pinned at 1.1 GHz. The helper
`dc1-gpu-freq` is the single writer — udev, `dc1-gpu`, and the panel all
call it — and persists `/var/lib/dc1/gpu-freq.conf` so the next boot
reapplies the last experiment before gdm starts. A session user in
`wheel` can persist in place (the conf file is 0664, the directory is
not writable). Thermal devfreq cooling still caps from the top;
panfrost's 50 ms autosuspend keeps the floor from costing idle power.

### Intermittent rendering and GPU wake latency (2026-09-12)

The development unit retained a persisted **545 MHz** floor despite the
812 MHz shipped default. Its live desktop advertised 120 Hz, scale 1.25,
transform 2 (portrait 180°), with `kms-modifiers` enabled. These are
configuration observations, not fresh scanout or panel-liveness measurements.

The new [offscreen completion probe](../../tools/performance/README.md)
ran on Mali-G57 MC2 / Panfrost, Mesa 26.2.2, kernel `7cc767cd0cff`, with
the same 1.1 GHz ceiling at both floors. Each sample draws eight blended
1200×1600 quads and waits for completion; a pixel readback validates the
render. With 120 samples per run, no concurrent CPU benchmark/build, and
20 ms idle gaps (below the configured 50 ms autosuspend delay):

| GPU floor | Median | p95 | Maximum |
| --- | ---: | ---: | ---: |
| 545 MHz | 7.925 ms | 8.239 ms | 11.522 ms |
| 812 MHz | 5.373 ms | 5.961 ms | 12.969 ms |

The higher floor reduced median completion time by 32% and p95 by 28% in
this workload, though the maximum was higher. Continuous rendering was
similar at both floors (3.857 / 3.977 ms median), consistent with both
allowing the governor to boost. The unit now persists **812–1100 MHz**.
No package default changed. This does not establish a desktop FPS gain.

**The r56 baseline exposed a separate wake-latency problem.** With 100 ms idle gaps,
three passes at each of 545, 812, and 1100 MHz produced unstable medians
and long tails: p95 reached 179.779 ms, maximum 199.818 ms. Pinning the
highest clock did not eliminate the stalls. In a further 812 MHz run,
5 ms sampling repeatedly found the probe in
`drm_syncobj_array_wait_timeout` while GPU `runtime_status` was `resuming`
(489 observations, versus 62 completion-wait observations while `active`).
That run had p50 89.191 / p95 108.113 / max 201.155 ms; a following
continuous run had p50 4.080 / p95 4.625 / max 7.140 ms. Observed SoC
temperatures stayed around 37–41 °C and cooling-device state snapshots
were zero. These samples point to the runtime-resume path, but do not
identify the responsible power-domain, regulator, clock, or driver operation.

The next performance investigation should trace GPU runtime resume and
repeat idle-gap versus continuous measurements alongside actual compositor
presentation. Do not hide the wake stalls by reporting only continuous
throughput, raise voltage, or remove autosuspend without measuring the
power/thermal tradeoff. CPU governors, display timing, and power-domain
sequencing were unchanged in this session.

### Timer granularity behind the wake stalls (kernel r57)

A privileged follow-up trace on 2026-09-12 narrowed the cause. The r56
kernel has `CONFIG_HIGH_RES_TIMERS` disabled and `CONFIG_HZ=250`.
`/proc/timer_list` reports **4,000,000 ns** resolution, and userspace
`clock_getres(CLOCK_MONOTONIC)` agrees. Requested sleeps of 20 µs,
200 µs, and 1 ms each took approximately **3.99 ms median / 4.03 ms p95**.
The live clock event/source are `arch_sys_timer` / `arch_sys_counter`.

An isolated runtime-PM/regulator/clock event trace captured a GPU resume
lasting **87.36 ms**: the first GPU power-domain resume consumed 75.36 ms,
the second 7.95 ms, then the GPU's own resume work another 4.00 ms.
Within the first domain, regulator operations repeatedly ended on 4 ms
boundaries (including a 12 ms voltage operation, 8 ms enable sequence,
and a 20 ms coupled voltage operation). The pinned drivers use
microsecond sleep/poll intervals; without high-resolution timers those
waits are rounded to ticks. This is a timer precision problem, not evidence
that voltage, clock ceilings, or electrical settling requirements are too low.
See the kernel documentation on
[delay and sleep mechanisms](https://docs.kernel.org/timers/delay_sleep_functions.html).
Raw traces remain local because they can include unrelated device state.

Kernel **r57** enabled `CONFIG_HIGH_RES_TIMERS=y`, now part of `jagar_defconfig`
and checked after `olddefconfig` by `aports/linux-dc1/required.config`. This also
selects `TICK_ONESHOT` and enables `SCHED_HRTICK` through its existing default.
The change leaves HZ=250, preemption policy, GPU/CPU frequencies, regulator
delays, autosuspend, and display timing alone. No driver polling loop is
replaced with a busy wait. High-resolution timers also permit more precise
compositor and userspace wakeups, but do not guarantee frame deadlines.
Since kernel `76fb6baa` idle CPUs are tickless (`NO_HZ_IDLE`, TEO); see
[performance](performance.md#kernel).

**Post-boot measurements (2026-09-12):** r57 booted as build #58, with
slot A marked successful and the previous slot retained as a proven fallback.
`timer-wake.py` reports 1 ns monotonic resolution; requested 20/200/1000 µs
sleeps measured 73.538/260.385/1080.038 µs median in the first post-boot run.
The reported resolution is not a claim of nanosecond scheduling accuracy.

The live persisted GPU floor was **700 MHz**, with the ceiling still
1100 MHz. Tests preserved that setting; this is not a matched-floor A/B
against the earlier 812 MHz run. CPU schedutil limits remained 500–2000 MHz
and 725–2200 MHz. The eight-layer 1200×1600 offscreen probe used 120 samples
per condition, and every pixel check passed:

| Idle gap | First boot p95 / max | Later boot p95 / max |
| --- | --- | --- |
| 0 ms | 4.074 / 5.865 ms | 4.074 / 4.099 ms |
| 20 ms | 6.368 / 7.085 ms | 6.437 / 6.685 ms |
| 100 ms | 8.113 / 9.892 ms | 8.200 / 8.368 ms |

The roughly 100–200 ms idle-gap stalls from r56 were absent in these runs,
even with the lower floor. This verifies a substantial reduction in the
measured offscreen wake workload; compositor presentation cadence and
long-duration thermal behavior still need separate measurement. On the later
boot, GPIO83 produced 120 rising TE edges in 1.016 seconds, confirming that
the panel TCON was running.

Several intervening boots rebooted after the reachability watchdog's 600 s
deadline, with the third consecutive fire entering fastboot. Their journals
showed userspace running and no panic, oops, lockup, or GPU-fault messages.
This is evidence of the recovery policy firing on an unavailable remote
access path, not proof of a kernel boot failure. The later reachable boot
completed systemd startup in 15.31 s. The exact failed reachability condition
on the earlier boots was not recorded by the watchdog and remains unresolved.

### Devfreq poll relaxed to 40 ms (2026-09-14)

`dc1-gpu-freq`'s `DEFAULT_POLL` moved from 20 ms to 40 ms: 25 devfreq
evaluations/s instead of 50/s while the GPU is awake. The poll is not
persisted in `gpu-freq.conf` — only `MIN_FREQ`/`MAX_FREQ` are, and
`write_limits()` rewrites the poll from `DEFAULT_POLL` on every apply — so
a provisioned device picks up the new value at its next apply with no
migration. This is a wake-rate change, not a smoothness one: 40 ms still
re-evaluates sooner than the kernel's 50 ms default, but about one 60 Hz
frame later than the 20 ms it replaces. The r57 timing table above was
measured at a 700 MHz floor and is not a before/after for this change; the
new poll has not been measured on hardware.

### Chromium WebGPU compatibility mode

On 2026-10-03, the live tablet ran Chromium `154.0.8037.92-r0`, Mesa
`26.2.3-r1`, linux r65 and device r105. The default Wayland launch rendered
through ANGLE/Panfrost but both core and compatibility WebGPU adapter requests
returned null. Mesa's [support table](https://docs.mesa3d.org/drivers/panfrost.html)
lists no Vulkan support for Mali-G57; the installed OpenGL driver does not
provide a Vulkan ICD.

Selecting `--use-gl=angle --use-angle=gles --use-webgpu-adapter=opengles`
allowed an explicit compatibility adapter. Adding `--force-webgpu-compat`
also allowed an ordinary `requestAdapter()` call. With those four flags in a
fresh Wayland process, the [execution check](../../tools/performance/webgpu-smoke.html)
compiled WGSL, computed all 64 expected integers, rendered 16 pixels with
RGBA readback `[255,128,64,255]`, and completed a WebGPU canvas submission.
The renderer was Mali-G57 MC2/Panfrost, the adapter was not a fallback, and
`core-features-and-limits` was absent. This verifies compatibility-mode
execution, not full WebGPU application coverage or physical panel output.

No unsafe WebGPU or sandbox-disabling flags were used. Renderer processes had
seccomp mode 2; the GPU process had seccomp mode 0 in both the default and
modified Wayland launches. That existing browser isolation limitation was
not fixed by this configuration. Device r108 packages the four flags; see
the [desktop guide](../gnome.md#chromium-webgpu) for restart and override behavior.

### Chromium rendering path

On 2026-12-10 (Chromium `158.0.8127.107-r0`, Mesa `26.3.2`, linux
`7.4_rc6-r2`, dc1-desktop r17) the shipped flags give full GPU acceleration:
`chrome://gpu` reports Ozone Wayland on the Panfrost render node, ANGLE over
GLES (`gl=egl-angle,angle=opengles`, passthrough decoder, Ganesh), hardware
compositing, rasterization, 2D canvas, WebGL and WebGPU, and four raster
threads. Nothing is blocklisted; the only "problems" are video encode and
generic driver workarounds. There is no hardware video decode: Chromium
lists "Video Decode: Hardware accelerated" but `vaInitialize` fails, no
decode profile is listed, and the SoC exposes no V4L2 codec device. Tile
updates are one-copy.

[`chromium-bench.py`](../../tools/performance/chromium-bench.py) compared
candidate flags in headless mode (the panel was off, so Wayland
presentation was not measured). Each was repeated two to three times,
interleaved, with screenshots pixel-compared against the shipped flags:

| Flags added to the shipped set | Result |
| --- | --- |
| none (ANGLE GLES) | Heavy page load 780–860 ms; 8000 px scroll at 58 fps, p95 16.8 ms, about 130% CPU (GPU process 82%) |
| `--use-angle=gl` (Alpine's default without dc1-desktop) | Same within noise; identical pixels. GLES stays for Dawn |
| `--enable-zero-copy` | Works (`Tile Update Mode: Zero-copy`), identical pixels, no gain; load −25 to +80 ms |
| `--num-raster-threads=2`, `--gpu-rasterization-msaa-sample-count=0`, `--enable-gpu-rasterization`, `--ignore-gpu-blocklist` | No change; GPU raster is already on and nothing is blocklisted |
| `--disable-gpu-rasterization` | Worse: scroll CPU 167% and more frames over 25 ms |
| `--disable-accelerated-2d-canvas` | Mixed: 2.2× faster for varied-width canvas strokes, but 3.5–5× slower for `drawImage` scenes and 1.8× the CPU |
| `--use-angle=vulkan` | Everything falls back to software: Mali-G57 has no Vulkan driver |
| `--enable-features=SkiaGraphite` | Stays disabled (needs Vulkan) |

No candidate improved the shipped set, so dc1-desktop ships no additional
flags. Headless results include raster and composition on Panfrost but not
KWin presentation or input; repeat with `--wayland` while the panel is on
before changing defaults.

## Frontlight

Two RT4539 chips light the panel: white on i2c-5 and amber on i2c-2. The
driver pairs the node labelled `lcd-backlight-amber` with `lcd-backlight` and
registers only `lcd-backlight`, whose brightness is the total luminance.
`/sys/class/backlight/lcd-backlight/device/warmth` (0 to `max_warmth`)
selects a constant-sum crossfade. Up to half the range, amber rises beside an
undimmed white channel. Above that, white dims while amber keeps rising, and
white is off at maximum warmth. One brightness or warmth request updates both
chips under one lock, so no intermediate colour is shown. Warmth is not
persistent and starts at 0.

Live brightness and warmth changes ramp on the 8 ms slope so the light
follows a drag instead of lagging it; the stock 128 ms slope is used only
for the screen-off fade. An optional `brightness-profile` property splits
live changes into up to eight frame-scale steps, using the long slope near
the target and the short one farther away; no shipped device tree sets it
yet, so this needs a full image to adopt.

GNOME Mobile 51's native brightness manager writes `lcd-backlight` directly
and owns the slider, automatic target, idle dimming and saved monitor
brightness. The `dc1-warmth@denv.it` extension adds a dedicated temperature
slider that writes only `warmth`. The device udev rule makes that attribute
`root:wheel 0664` when the driver binds. Provisioning adds the owner to
`wheel`. On a kernel without the paired driver, which still exposes two
backlight devices, the extension falls back to its userspace two-channel
mixer through logind's `Session.SetBrightness`.

### Boot-time lighting

The `dc1-frontlight` OpenRC service needs `dc1-display-gate`, orders after
`sddm` and backgrounds `/usr/libexec/dc1-frontlight`. Every 0.1 s the helper
checks for a compositor process (`kwin_wayland`, `sway`, `phoc`,
`gnome-shell`) and for a DRM connector whose `enabled` attribute reads
`enabled`. With `jagar_skip_drm_client` no in-kernel client modesets, so the
connector is enabled only by the compositor's first commit. Once the
compositor has run for 1 s and the connector has been enabled for 0.4 s, the
helper writes brightness 10, but only if `lcd-backlight` still reads 0, so a
level KWin restored from `kwinoutputconfig.json` is kept. `bl_power` and
`warmth` are untouched. After 30 s without both signals it still lights a
dark panel.

A modeset connector is not proof of presentation. The 0.4 s grace covers the
commit-to-glass time measured on one boot (0.32 s); no compositor exposes a
trustworthy presentation signal for the session's first composed frame, so
the grace stays until one does.

Under Plasma Mobile, the **Warm Light** quick setting and the Frontlight &
Warmth app write `warmth` through the same udev permissions. The app's
brightness slider calls PowerDevil's `org.kde.ScreenBrightness` (falling back
to logind's `Session.SetBrightness`), because `brightness` stays root-only and
PowerDevil must see the change. The tile, the app and `dc1-warmth` show
percentages scaled onto `max_warmth` (255 on the current
driver): white stays undimmed up to 50%, and 100% is amber only.

The matched settings daemon consumes SensorProxy and retains its native
normalization and smoothing. The DC-1 schema override enables
`ambient-inverted`: it transforms a finite nonnegative raw reading to
`1 / (1 + reading)` before normalization, increasing frontlight in darkness
and reducing it as ambient light rises. Zero remains a valid dark reading;
negative or nonfinite readings are ignored. This policy does not convert
raw counts into calibrated lux. Automatic brightness remains controllable
through Settings, and the brightness slider sets the native manual bias.

The extension retains the older GSD echo-tracking path for a rollback to
GNOME Mobile 48. The compositor upgrade, automatic response, amber mixing,
blank/wake, and lock-screen controls require validation on the same
candidate package set before marking hardware acceptance complete.
