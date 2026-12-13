# Documentation

The [project README](../README.md) summarizes support and installation risk.
Use guides for procedures and subsystem references for current constraints
and the measurements supporting them. A successful build is not hardware validation.

## Install and use

| Guide | Covers |
| --- | --- |
| [Installation](installation.md) | Prerequisites, unlocking, on-device and Linux-host installation, updates, buttons, charging mode, and recovery limits |
| [Migrate from postmarketOS and GNOME](migration.md) | Back up, verify the off-device copy, install Alpine and restore your files |
| [USB docking](usb-docking.md) | Driver coverage, modules package, dock compatibility and acceptance tests |
| [Battery and charging](power.md) | Charge profiles, battery percentage limitations, and owner controls |
| [Waydroid Manager](waydroid.md) | Install, open, diagnose and remove Android |
| [Plasma Mobile](plasma-mobile.md) | Default Wayland desktop, login and unlocking, keyboard, Vellum look and acceptance checks |
| [Legacy GNOME desktop](gnome.md) | Earlier postmarketOS integration and Chromium WebGPU notes |
| [Debugging](debugging.md) | Installer diagnostics, USB consoles, boot failures, and safe collection of evidence |
| [Security and debug channels](security.md) | Which channels are exposed in each boot mode and what access they grant |
| [Last-resort preloader recovery](preloader-recovery.md) | The limited `misc` repair path; requires vendor files not distributed here |

## Build and contribute

| Guide | Covers |
| --- | --- |
| [Building from pinned sources](building.md) | Host requirements, rootfs exports, boot images, and CI release assembly |
| [Release versions and publication](releases.md) | Retained numbered builds, rolling `alpine-latest`, manual tags, and rerun behavior |
| [Local kernel development](kernel-development.md) | Native kernel package build, configuration checks, and how kernels reach the tablet |
| [Contributing](../CONTRIBUTING.md) | Validation, package versioning, public-data rules, and review discipline |
| [Operational instructions](../CLAUDE.md) | Build, boot, hardware, and CI invariants (`AGENTS.md` links to this file) |
| [Roadmap](roadmap.md) | Open acceptance work and hardware-session runbooks |
| [Verification ledger](verification.md) | Dated results, tested package versions, and unverified claims |

## Hardware references

[Hardware architecture and specification](hardware.md) explains the board,
DT delivery, and A/B update model. Subsystem references describe operating constraints and measured limits.
Build revisions come from `scripts/versions.env`, not measurement dates.

| Subsystem | Record |
| --- | --- |
| Display, GPU, and front light | [Display](hw/display.md) |
| Touch, pen, and buttons | [Input](hw/input.md) |
| Speakers and microphones | [Audio](hw/audio.md) |
| Wi-Fi and Bluetooth | [Wireless](hw/wireless.md) |
| USB gadget, host, and Type-C roles | [USB](hw/usb.md) |
| Fuel gauge, chargers, PD, and RTC | [Power hardware](hw/power.md) |
| Suspend and wake | [Suspend](hw/suspend.md) |
| Service CPU, I/O and process limits | [Resource controls](hw/resource-control.md) |
| Boot time, idle cost, compositor and launch tuning | [Performance](hw/performance.md) |
| Thermal zones and cooling | [Thermal](hw/thermal.md) |
| Accelerometer and other sensors | [Sensors](hw/sensors.md) |
| UFS and microSD | [Storage](hw/storage.md) |

## Source map

| Directory | Purpose |
| --- | --- |
| [`aports/`](../aports/) | The eight Alpine recipes: kernel, device base, audio, desktop, and the patched eudev and Plasma packages |
| [`scripts/`](../scripts/) | Source pins, checkout preparation, package/rootfs builds, exports, signing, and offline verification |
| [`installer/`](../installer/README.md) | Installer and system initramfs, touch UI, USB host fallback, and offline tests |
| [`boot/`](../boot/README.md) | DT swap payload and Android boot-image packing and verification |
| [`tools/performance/`](../tools/performance/README.md) | GPU throughput, idle-gap latency, frame pacing, app launch, boot timeline and idle sampling tools |
| [`tools/usb/`](../tools/usb/README.md) | Read-only USB hub, Billboard and DisplayPort AUX diagnostics, with offline tests |
| [`tools/i2c-survey/`](../tools/i2c-survey/README.md) | Read-only RT9471, pack-gauge and `0x49` sensor survey, with an offline command-list test |
| [`tools/power/`](../tools/power/README.md) | Charging and thermal measurements, screen-off discharge, awake PMIC alarm checks and timed suspend comparisons |
| [`tools/i2cbb/`](../tools/i2cbb/README.md) | Controlled hardware re-measurement utility; not a build dependency |
| [Build workflow](../.github/workflows/build.yml) | Complete public-runner verification, build, and release contract |

Kernel source lives in the public
[`denysvitali/dc-1-linux-kernel`](https://github.com/denysvitali/dc-1-linux-kernel)
repository, branch `jagar-v7.4`. The exact revision used here is in
[`scripts/versions.env`](../scripts/versions.env). Private lab repositories,
raw captures, credentials, and vendor downloads are not documentation inputs.

## Keeping documentation focused

Each page has one role: README for support and the quickstart, guides for
procedures, subsystem references for constraints, verification for tested
claims, and roadmap for open work. Link to the owning page instead of copying
its detail. Remove obsolete procedures, migration diaries and completed tasks;
Git preserves earlier versions. Keep dates and artifact versions when they
limit the validity of a measurement. Do not turn software checks into claims
of physical hardware acceptance.
