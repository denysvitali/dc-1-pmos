# Working on dc-1-pmos

This public repository builds and documents **vanilla Alpine Linux** (OpenRC +
elogind + Plasma Mobile 6.8) for Daylight DC-1 (`jagar`, MediaTek MT8781/MT6789).
The supported installation boots `installer-boot.img` from `boot_a`, provisions
an account on-device, then writes `userdata` and the system boot image. The USB
host installer is the fallback. Read [docs/README.md](docs/README.md) for the
documentation map.

`AGENTS.md` is a tracked symlink to this file. Edit `CLAUDE.md`, preserve the
symlink, and keep these instructions about current behavior and constraints.
Implementation details belong in the relevant guide, not a running diary here.

## Start and finish a task

1. Check `hostname`, `git fetch`, and `git status`. Confirm your base is
   `origin/main` before editing; a local `main` that was left alone for a
   while can be dozens of commits behind. Preserve existing worktree changes.
2. Read the relevant guide and implementation before editing. Work directly
   on `main`; keep changes focused and stage only the work you reviewed.
3. Run the checks appropriate to the change. Review the complete staged diff
   and `git diff --cached --check`; commit and push `main` when done.
4. After pushing, inspect the actual GitHub Actions run. Report its observed
   state; a green build does not prove a hardware boot.

Never use `reset --hard`, `checkout --`, or other destructive Git commands
without explicit approval. Keep generated caches, firmware, APKs, images and
raw device captures out of Git. Check status after builds.

If hostname is `dc1`, you are on the live tablet:

- Alpine/postmarketOS is native aarch64; no qemu is needed.
- Check `command -v ssh` rather than assuming a historical user-root path.
  Git uses the `github-dc1-pmos`, `github-dc1-linux`, and
  `github-dc1-linux-kernel` aliases in `~/.ssh/config`.
- `sudo` needs an interactive password; do not assume unattended access.
- Reboots, service shutdowns, partition writes and large builds can remove
  the only recovery channel. Do not perform them casually.

## Public data and trust

Work is scoped to `denysvitali/dc-1-pmos` and
`denysvitali/dc-1-linux-kernel`. Private repositories and local lab material
are not inputs to public changes.

Never publish credentials, `authorized_keys`, private keys, password hashes,
device serials, factory dumps, recovery logs containing internal state, or
proprietary Android blobs. Ignored files are not a security boundary.

MT7902 firmware and `regulatory.db` come from upstream `linux-firmware` and
`wireless-regdb` at build time, checked by exact size and SHA-256. A same-named
stock blob is not a substitute. Preserve the hash and provenance of the
explicit exception, `boot/boot-signature.bin` (4096-byte vendor-derived AVB0
page); it does not authorize adding other vendor data.

`DC1_APK_PRIVATE_KEY` belongs only in CI secrets and temporary signing files.
The committed `dc1-apk.rsa.pub` is public. Repository repair must refuse to
replace a differing existing key or repository list silently.

## Sources, packages and builds

`scripts/versions.env` pins `ALPINE_BRANCH=edge`, `KERNEL_COMMIT`,
`KERNEL_VERSION`, and `SOURCE_DATE_EPOCH`. Reproduce pinned commits, never
floating branches. Kernel source is the public kernel repository's clean
rebased linear series (`jagar-v7.4`) on mainline Linux at `KERNEL_COMMIT`,
with `scripts/rebase-mainline.sh` for single-command mainline upgrades.

Eight standard Alpine recipes under `aports/` produce twelve runtime APKs (zero
`pmaports` / `pmbootstrap` / `postmarketos-*` / `systemd` dependencies):

| Recipe under `aports/` | Output |
| --- | --- |
| `linux-dc1` | Kernel (`linux-dc1`) and modules (`linux-dc1-modules`) APKs |
| `dc1-base` | Core hardware bring-up, A/B boot sync, OpenRC init scripts, udev/hwdb, `dc1-migrate`, signing key & repo config |
| `dc1-audio` | ALSA UCM2 profile, WirePlumber fragment, and speaker mixer bring-up |
| `eudev` | Alpine's `eudev` 3.2.15 (`eudev`, `eudev-libs`, `eudev-openrc`, `eudev-hwids`, plus published-only `eudev-dev`) plus a backport of upstream `ff2eb096`: queued events own copies of their devpath/devnode strings, because udevd otherwise compares freed strings and segfaults under musl during coldplug (then `udev-settle` stalls 120 s and late modules are not autoloaded). `pkgrel` >= 100; drop once Alpine ships eudev >= 3.3 |
| `dc1-desktop` | Plasma Mobile 6.8 on OpenRC + elogind, SDDM Wayland autologin, the Vellum greyscale look, frontlight/GPU/charging settings apps |
| `plasma-nm` | Alpine's `plasma-nm` plus one patch: the mobile Wi-Fi KCM switch toggles the radio only on a user tap (otherwise it toggles forever). `pkgrel` >= 100 so it beats Alpine; rebase when Alpine bumps `pkgver`, drop once upstream ships the fix |
| `plasma-keyboard` | Alpine's `plasma-keyboard` plus one patch: a compact floating Breeze keyboard (25% of screen height capped at width / 4.2, an outlined card the user can drag and resize) instead of a 30%-of-height panel. `pkgrel` >= 100; rebase when Alpine bumps `pkgver` |
| `plasma-mobile` | Alpine's `plasma-mobile` (its `0001` patch and flashlight rule unchanged) plus `0002`: Vellum quick settings, no shell text shadows, an ink-on-paper lock screen and task switcher, and Folio colours that follow the scheme; `0003`: `startplasmamobile` keeps the inherited `XDG_CONFIG_DIRS` order so dc1-desktop's autostart overrides win; `0004`: apps launched through `ShellUtil::launchApp` inherit a uclamp.min 1024 boost that is cleared two seconds after the last launch, returning the shell to its floor or to 0 if it was still in its start-up boost (fair-class tasks only: the kernel reports 1024 for an unclamped RT task, which must never be reset). `0005`: the lock screen builds its PIN keypad in a Loader after the greeter's first frame. `0006`: the status bar draws an ink charging bolt beside the battery icon, because Breeze's PositiveText plug is invisible on the Vellum fill. Shell QML is mostly compiled into the plugins (the lock screen's QML is loaded from disk), so it cannot be themed from outside; KWin keeps a loaded effect's QML until it restarts. `pkgrel` >= 100; rebase when Alpine bumps `pkgver` |

- Bump a recipe's `pkgrel` whenever its recipe or effective inputs change.
  CI reuses unchanged versions; an existing published APK filename must
  retain identical bytes.
- Keep recipes conventional standard Alpine `APKBUILD`s. Use POSIX `sh` unless
  a script requires another shell; retain `set -eu` and fail-closed validation.
- `linux-dc1-modules` owns all of `/lib/modules`, including kmod indexes;
  `linux-dc1` depends on its exact version. Export, signing, installed-version
  parity, and `dc1-update` cover all twelve runtime APKs.
- Kernel C and host tools use LLVM 20 + Rust/bindgen (for Linux 7.4+ Rust
  Binder): `LLVM=/usr/lib/llvm20/bin/`, `LD=/usr/bin/ld.lld`,
  `HOSTLD=/usr/bin/ld.lld`, `CC="ccache clang-20"`, `HOSTCC="clang-20"`
  (single-token `HOSTCC` is required by `rustc -Clinker=$(HOSTCC)` for Rust
  proc-macros).
  Only `mediatek/mt8781-daylight-jagar.dtb` is built in the `HOSTCC=gcc` pass.
  Keep ccache positive-control verification and `aports/linux-dc1/required.config`
  checking after `olddefconfig` (preserving `CONFIG_HIGH_RES_TIMERS=y`,
  `CONFIG_MN29005=m`, `CONFIG_RUST=y`, `CONFIG_ANDROID_BINDER_IPC_RUST=y`,
  `CONFIG_IKCONFIG_PROC=y`, `CONFIG_DRM_DISPLAY_DP_AUX_CHARDEV=y`, and modular
  optional dock drivers). Keep AUX diagnostics read-only and opt-in for DPCD reads.
- Resolve Alpine packages from the signed edge index via
  `scripts/bootstrap-alpine-apk.py` and committed Alpine keys in
  `scripts/alpine-keys/`; fail closed on untrusted keys or integrity failures.
- The shipped image boots Vanilla Alpine OpenRC + elogind + SDDM (Wayland) into
  Plasma Mobile 6.8 with autologin to the build-time `dc1` account; provisioning
  renames that account and updates `/etc/sddm.conf.d/10-dc1.conf`. SDDM
  reads every file in `sddm.conf.d`, so `dc1-desktop`'s post-upgrade must fold
  a packaged `10-dc1.conf.apk-new` in (keeping the owner's `User=`) and remove
  it; a stray copy's `User=dc1` breaks autologin. Keep
  `/etc/tcb` mode `0711` so non-root `unix_chkpwd` works for screen lockers.
- The Vellum look (see [Plasma Mobile](docs/plasma-mobile.md#vellum-look))
  is designed for a greyscale panel: hierarchy by luminance, never hue; no
  blur or translucency. `plasma-mobile-envmanager` pins
  `LookAndFeelPackage=org.kde.breeze.mobile`, so `dc1-desktop` shadows that
  id under `/usr/share/dc1/xdg-data` (prepended by `/etc/profile.d/dc1-vellum.sh`).
  Bump `_dc1_look_rev` there when the look-and-feel defaults change. Never
  ship keys the envmanager locks (`kwinrc` blur/convergence/task-switcher/
  screen-edge plugins, `[Windows]` `BorderlessMaximizedWindows`/
  `InteractiveWindowMoveEnabled`/`Placement`, `[Input]`, `[Wayland]`,
  decorations); its locks are per key, so `/etc/xdg/kwinrc` may set other
  keys such as `[Windows] OverlayVirtualKeyboardOnWindows`.
- Use `dc1-migrate` (`scripts/dc1-migrate.sh`) for upgrading between releases
  or backing up/restoring user data across a clean reflash. Keep the packaged
  copy identical. Stream backups to a private file outside the selected home,
  check the archive before replacement and verify an off-device copy before erasing.

The rootfs builder (`scripts/build-packages.sh` + `scripts/build-rootfs.sh`) is
pure Alpine `abuild` + `apk.static --root`, non-deploying, writing regular files
only; never use fastboot, SSH/SCP, or block-device targets in the build path.

See [building](docs/building.md) for commands and artifact inventory,
[releases](docs/releases.md) for publication,
[kernel development](docs/kernel-development.md) for local builds and rollback,
and [optional sessions](docs/plasma-mobile.md) / [Waydroid](docs/waydroid.md).
Local kernel installation requires the legacy systemd confirmation service.
OpenRC uses published upgrades. Local updates preserve the running stub, DTB and ramdisk. DT/initramfs
changes require the full image workflow. Root-only rollback records stay
outside Git in `/var/lib/dc1/local-kernel`.

## Boot and partition boundaries

- Initial installation writes only `boot_a`, `userdata`, and required A/B
  boot-control data in `misc`. Confirm erasure explicitly on the touch path.
  Check the system image and boot target before opening `userdata` for writing.
  Installed updates use the inactive boot slot. Serialize boot sync and verify
  the fallback is proven before writing. Priority changes on arm, so keep
  `/run/dc1-boot-sync.pending` until reboot to prevent premature confirmation.
  Never introduce normal writes to `preloader`, `lk`, `dtbo`, `vendor_boot`
  or UFS boot LUNs. `lk` and `dtbo` are authenticated.
- Persistent root is ext4 labelled exactly `jagar-root` on `userdata`.
  Missing root enters rescue. `deviceinfo_flash_method="none"` is intentional;
  generic pmbootstrap flashing is not supported.
- LK supplies its signed DT plus signed overlay, not `vendor_boot`'s DTB.
  Both boot images must use `boot/dtbswap` to deliver our mainline DT.
  Require `KERNEL_DTB`, assert both payloads, and preserve the stub's fallback
  to LK's original FDT. No plain boot-image or vendor_boot deployment path.
- Boot images require header v4, gzip kernel, legacy-frame LZ4 ramdisk and a
  nonzero 4096-byte AVB0 signature page. `boot/repack-boot.sh` owns packing
  invariants; `boot/mkboot` verifies byte-identical round trips.
- The kernel APK, rootfs kernel and both boot images must contain the same
  kernel. Both payloads must carry the exported DTB after the shared
  `/chosen` preparation. Recheck this and final manifests after assembly changes.
- LK constructs the command line; the header cmdline is not a reliable
  diagnostic or slot marker. Use the LK ring and persisted failure logs as
  described in [debugging](docs/debugging.md). Do not rely on pstore.

## Hardware constraints

Read the relevant [subsystem reference](docs/README.md#hardware-references)
before changing drivers, DTS, power policy or desktop integration.

| Area | Requirements to preserve |
| --- | --- |
| USB | `dr_mode = "otg"`; keep `g1` bound in host mode. Never remove configfs gadget objects to switch roles. MT6375 TCPM owns VBUS; keep jagar's `mediatek,force-vbus-valid` override applying in device mode too (`VBUSVALID`/`AVALID`/`BVALID` asserted, `SESSEND` clear), because the UTMI VBUS input stays at session end while TCPM negotiates. Removing the device-mode branch drops gadget enumeration; because of it the MUSB glue must end a device session like a detach (PHY to OTG mode and power-cycled, so SESSEND is seen) before forcing ID low for host; clearing `DEVCTL.SESSION` alone leaves B-device (`0x99`) and DR_SWAP to host times out. PIO-only MUSB must not advertise `HCD_DMA`. The MT6375 port's DisplayPort altmode exists only so docks connect their USB 2.0 hubs; offer pin assignments C/E, never multi-function D (the dock then routes downstream USB to SuperSpeed pairs MUSB cannot use). Source PDO stays 5 V/500 mA pending electrical/thermal validation. |
| Display | Logs and frame IRQs do not prove lit glass. Verify TE GPIO83 or DCS `0x0a` (`0x9c`); a timed-out DCS read can prevent re-enable until reboot. Clear `DSI_SW_CTL_EN` on all five lanes, including D3 at `0x0544`. Keep full panel timings and the 60 Hz preferred default; the 120 Hz mode is an experiment. |
| Frontlight mix | `rt4539.c` pairs `lcd-backlight-amber` with `lcd-backlight` by label and registers only `lcd-backlight` (total luminance); the white chip's `warmth` attribute sets the mix, and one request updates both chips. Keep both labels together. Live brightness and warmth changes use the 8 ms slope (frame-scale steps once the DTS carries it); the screen-off slope is only for the fade, whose power-down is deferred except in system suspend. GNOME's native brightness writes the device directly; `dc1-warmth` writes only `warmth` (udev: `root:wheel 0664`) and keeps its two-device mixer solely for kernels without the pairing. |
| Frontlight mirror | `dc1-screen-backlight` mirrors DRM `dpms` onto every backlight `bl_power` file (0/4), never `brightness`, and writes only on observed state changes. Keep the 500 ms DRM poll: there is no DPMS uevent, and a GNOME-only D-Bus signal would lose sway. The systemd unit and the OpenRC script must both keep their `--restore` stop hook. |
| Desktop geometry | Keep at least 12 device px at edges and about 40 px in corners. Lock-sheet OSK padding targets the parent of the unlock dialog's `_stack`, never its background-first child. |
| Optional sessions | Alpine ships Plasma Mobile with SDDM. GNOME Mobile, GDM and the Plasma install/remove helpers belong to legacy postmarketOS. Keep those helpers guarded by the OS ID. On legacy systems `dc1-session` writes the AccountsService session and `dc1-orientation` stands down when `org.kde.KWin` owns the session. Keep `/etc/tcb` mode 0711 for non-root password checks. Waydroid tooling never installs kernels or writes boot slots. |
| GPU | `dc1-gpu-freq` is the sole min/max writer; keep thermal cooling and autosuspend. Default floor is 812 MHz with 40 ms poll. Measure continuous and idle-gap p95/max using `tools/performance/`; throughput alone is not smoothness proof. Keep `/etc/profile.d/dc1-kwin-gpu.sh` (`KWIN_DRM_DEVICES=<panfrost renderD>:<mediatek card>` followed by any `udl`/`gud` cards present at login): without it, and without `/dev/udmabuf`, KWin lists the display-only card first in its dmabuf v6 feedback and every Wayland client silently renders with llvmpipe. KWin reporting Panfrost does not prove clients do; check client `llvmpipe` threads or `eglinfo -B -p wayland`. |
| Wayland only | The Plasma session runs without X11: `/etc/profile.d/dc1-wayland-only.sh` puts `/usr/libexec/dc1/wayland-only/kwin_wayland_wrapper` first in PATH, which drops the `--xwayland` that `plasma_session` hardcodes. Do not add `xwayland`; with the lazy X socket but no server, X clients (kded6) block forever and volume keys die. |
| CPU hints | The Wayland-only shim starts KWin through `/usr/libexec/dc1-uclamp 384` (dc1-base), so its 60 Hz paint is not left at the A55's lowest clocks; it must exec KWin unclamped if the helper is missing or the clamp is refused. Above about 500 KWin no longer fits the A55s and drifts onto the A76s. KWin's own helpers (plasma-keyboard, `kscreenlocker_greet` and its PAM workers) keep the inherited floor on purpose: it cut the greeter's post-PIN teardown from 280 to 190 ms. KWin and plasmashell (via dc1-desktop's `org.kde.plasmashell.desktop` autostart override) start with a ten-second 1024 boost (`dc1-uclamp -b 1024 -t 10`) whose watcher restores the floor, lifting tree tasks another boost's cleanup left below it. Launch boosts stay time-bounded: an inherited clamp never decays, so anything else that hands one to a child must clear it, and `0004` never restores the shell to a 1024 clamp. `dc1-launch-boost` (proc-connector exec events) boosts only visible `.desktop` app binaries, never shells, interpreters or RT tasks, rate-limited, and exits 0 without the connector. Keep `sched_util_clamp_min_rt_default` at 1024 (panfrost job IRQ, CRTC commit and touch threads rely on it); `90-dc1.rules` instead runs `dc1-kthread-little mt76-` on `wlan0` add, confining the mt76 SDIO kthreads to the A55s at uclamp.min 0. The same shim exports `QML_FORCE_DISK_CACHE=1`, which overrides the `QML_DISABLE_DISK_CACHE=1` that `kscreenlocker_greet` sets for itself, so the lock screen QML is not recompiled on every lock; it relies on Qt's atomic cache writes and size check. |
| Battery | BQ78Z100 stays disabled until live ACK/protocol measurement. Keep the calibrated `mt6358-fg` fallback. Record the single-use anchor only on orderly shutdown. Check its age (maximum ten minutes) before applying the software clock floor. |
| Charging | Keep RT9471 disabled and active-low GPIO151 CE high until routing, current sharing, thermals and pack-temperature enforcement are established. Do not enable a second charger blindly. |
| Sensors | AP and SCP must not own the same pins. MC3416 uses AP i2c6. MN29005 raw ALS uses AP i2c1 at `0x49`, revision `0x1288`, with DT coldplug and SCP disabled; do not create a duplicate client. If DTS gains panel `rotation = <180>`, remove the matching accelerometer mount-matrix compensation. |
| Audio | Keep `dc1-audio` and UCM mixer sequences in sync. Speakers use LoudSPK headphone routes and `Ext_Speaker_Amp`; DMIC capture uses UL1/device 9, `Mic Type Mux=DMIC`, `MTKAIF_DMIC=Off`. No headset/analog-mic paths. |
| Audio services | Keep `55-dc1-audio.conf` and `pipewire-pulse`. WirePlumber >= 0.5.16 fixes the nil-name crash in `alsa.lua` upstream. |
| Suspend | Keep sleep opt-in until current-build display resume and a wake path are proven. `/etc/xdg/powerdevilrc` sets PowerDevil `AutoSuspendAction=0` in every profile. The owner switch applies both the marker and OpenRC service immediately. A restored marker alone must never start the service. Require 60 seconds of confirmed DRM/frontlights off on battery, with one elogind suspend attempt per screen-off cycle. Keep timed wake tests and chrony-synchronized PMIC write-back mutually exclusive. Never overwrite a pending wake alarm. A watchdog cannot provide timed sleep recovery. |

Preserve script/event support (`BINFMT_SCRIPT`, `EPOLL`, `SIGNALFD`, `TIMERFD`,
`EVENTFD`), built-in FUSE, Landlock/BPF LSM dependencies, securityfs, kernel
BTF, uinput/uhid, and Bluetooth RFCOMM/BNEP. Keep unprivileged BPF disabled
and the LocalSearch musl `LD_LIBRARY_PATH` drop-in for confined extractors.

### Headless charging and updates

OpenRC selects the experimental `dc1-charging` runlevel once during boot,
before USB gadget and GPU setup. Keep the display gate available to the
guarded DRM shutdown helper. Keep the monitor and both exit paths working
even if display shutdown fails.

- Charging mode requires VBUS, completed first-boot provisioning, no opt-out,
  and either authoritative charger boot reason or a fresh clean-poweroff flag.
- Read the last `BOOT_REASON` from the fresh LK ring only when its handoff
  tail marker is present. Reason 1 votes charging; reasons 3/4/5 force normal
  boot. Other/unreadable reasons use the flag fallback. Do not modify dtbswap
  to carry this information.
- Keep the decision read-only. Consume the flag once per boot and expire
  it after seven days. Only explicit poweroff followed by OpenRC shutdown
  records a flag. Reboots must not leave one.
- Keep the dedicated charging-mode power-key reader: global logind policy
  ignores this key. Preserve `/var/lib/dc1/no-charging-mode` opt-out.
  The last-session summary is optional. Recording it must never block either
  exit or trigger periodic storage writes.
- Network loss never triggers an automatic reboot. Keep the hardware watchdog
  and rescue lease, and retirement of legacy reachability watchdogs.
- Installed systems ship no unauthenticated debug-shell service or USB log
  streamer. Normal system initramfs boots start neither; physical USB rescue
  is reserved for failed boots and installer mode. Charging mode excludes
  USB networking and DHCP as well as remote login daemons.
- Automatic updates and parity checks cover all twelve runtime APKs. Verify
  the release index with the installed DC-1 key. Keep `dc1-update --check`
  read-only and available on explicit request even when upgrades are disabled.
  Upgrades respect `/var/lib/dc1/no-auto-update`. `crond` (default runlevel only, enabled
  once behind `/var/lib/dc1/crond-enabled`) runs the hourly `dc1-periodic`
  entries, which start `dc1-update --cron` and `dc1-fstrim` weekly; they never
  reboot and defer on a discharging battery below 30 %. Upstream versions
  must strictly lose to ours; bump `pkgrel` rather than bypassing the
  comparison gates.

## CI and release contract

`.github/workflows/build.yml` runs on every push to `main`, PR and dispatch,
without path filters. Verification is on x86 Ubuntu; builds are native arm64.
Queue only arm64 builds per ref so verification can run immediately. Keep the
kernel compiler cache separate from package reuse for warm builds.
Preserve package/ccache reuse, cache ownership, local APK public-key restoration
into `config_apk_keys`, and final checksums.

PRs receive artifacts without the APK index and never receive signing secrets.
Publishing must fail without `DC1_APK_PRIVATE_KEY`. Vanilla Alpine publishes
retained `alpine-build-<N>` tags and advances the opt-in **`alpine-latest`**
rolling release, never overwriting the legacy postmarketOS `latest` release so
existing users remain unaffected until they explicitly opt in (`dc1-migrate opt-in`).
Default the installer to `alpine-latest`. Verify existing APK identities before
publication. Upload packages before the signed index and publish `SHA256SUMS` last.
See [releases](docs/releases.md) for dispatch/rerun rules.

Export provenance is rootfs-only (`flash_method=none`, no boot image).
Release assembly records `flash_method=dc1-installer`, boot images, complete
installer deployability and the full commit. Keep `hardware_verified=false`
until the exact published artifact set completes hardware acceptance.

Preserve the split Claude review workflows: untrusted PR review has read-only
permissions, no secrets, no persisted credentials and a read-only toolset;
the trusted `workflow_run` poster validates PR/head SHA and treats the body
as data. Never move secrets/write permissions into PR review or switch to
`pull_request_target`.

## Validation and documentation

Run narrow checks first, then relevant offline gates when practical:

```sh
sh scripts/check.sh --check-deps
sh scripts/check.sh
```

The shared local/CI runner also accepts `syntax`, `packaging`, `installer`,
`c`, `go`, and `dtbswap` groups. It never installs dependencies or deploys;
Go may download its declared toolchain or modules on the first run. See
[contributor setup](CONTRIBUTING.md#local-setup) for prerequisites.

`sh scripts/check.sh installer` discovers `installer/tests/test-*.sh` by
glob, so a new test runs before it is committed, but only under that naming.
Run the gates against the tree you are about to commit: an `MM` entry in
`git status` means the staged copy differs from the one you tested, so stage
again and re-read the staged diff rather than trusting an earlier green.
`sh -n` on a referenced helper fails when the file is missing, so a rename or
helper deletion must update `scripts/verify.sh` in the same change.

Before reporting a push as good, check the run itself. For a repository you
do not administer, job logs are not retrievable through the public API (the
logs endpoint returns 403), so read the check annotations and the named
failing step, and report which step failed rather than guessing a cause.

Use `actionlint` for workflow changes, or at least parse YAML. Documentation
edits need link/anchor and command checks, not a hardware boot.

Keep README focused on users, guides on procedures, subsystem references on
current constraints, and the roadmap on open acceptance work. Keep only
measurement dates/versions needed to bound a claim; Git retains the development
history. Remove superseded narratives and completed task lists. Update these
instructions when build, release, partition or hardware contracts change.
