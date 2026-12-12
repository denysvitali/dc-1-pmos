# Building from pinned sources

This repository builds modular Vanilla Alpine APKs from eight recipes under
`aports/`: `linux-dc1` (kernel + `linux-dc1-modules`), `dc1-base`,
`dc1-audio`, `dc1-desktop` (Plasma Mobile 6.8 on OpenRC + elogind), and patched
`eudev` (queued-event use-after-free fix; `eudev-libs`, `eudev-openrc`,
`eudev-hwids` and `eudev-dev` move with it), `plasma-nm` (Wi-Fi settings switch
fix), `plasma-keyboard` (compact floating panel) and `plasma-mobile` (greyscale
quick settings). These produce a pure
Alpine edge rootfs (zero postmarketOS / pmbootstrap dependencies) and both
installer and system `dtbswap` boot images. The
[build workflow](../.github/workflows/build.yml) is the complete release recipe.
Local rootfs export is an intermediate output, not a complete installer release.
For kernel-only work on the DC-1, use [local kernel development](kernel-development.md).

## Fast feedback

Watch the **verify** job for the first result. It runs the offline checks
without waiting for earlier releases. Only the arm64 **build** jobs queue
per ref. The five-minute target is for verification, not a guarantee for
compilation, image assembly or publication. To check locally, run
`sh scripts/check.sh syntax packaging installer c go` or select fewer groups.

CI restores APKs, the matching local abuild configuration and Alpine package
downloads together, keyed by the eight recipes. A partial hit supplies prior
versions for the package reuse checks. A recipe is reusable only when all
of its published APKs are present, including the eudev splits and development
package. Only a missing kernel or
modules APK needs the separate compiler and distfile cache. A cold package
cache first tries the previous combined cache to preserve published APK bytes.

## Host and dependencies

For documentation and local regression checks, begin with
[contributor setup](../CONTRIBUTING.md#local-setup). The shared check runner
reports its dependencies without creating build chroots. The requirements
below apply to building rootfs and boot-image artifacts.

Use a Linux build host with enough disk space for Alpine chroots, kernel
objects, caches, and rootfs exports. CI uses `ubuntu-24.04-arm` for native
aarch64 builds and `ubuntu-24.04` for offline verification. Prefer CI for full
builds when working on the tablet; do not consume its recovery system's free
space or assume unattended `sudo` is available.

The rootfs path needs Git, Python 3, curl, tar, zstd, checksum/coreutils tools,
e2fsprogs, and privileges for Alpine chroots. Pigz speeds up rootfs
archive creation. The workflow installs the remaining host packages explicitly.
The kernel's clang/LLVM 20 toolchain is installed in the abuild chroot; it is
separate from the host compiler used for the small DT swap stub.

Boot-image assembly additionally uses a C compiler with static linking, Go
(the version is declared in `installer/gotools/go.mod`), lz4, cpio, xz,
binutils, and dtc (`fdtget`/`fdtput`). The stub requires clang, LLD, and
llvm-objcopy. CI explicitly uses LLVM 19 for the hardware-proven stub; the
Makefile defaults to Alpine's LLVM 20 path. Root is needed for initramfs device
nodes. The installer builder resolves Alpine busybox-static from edge;
Ubuntu's busybox-static lacks required applets.

## Source and package identity

[`scripts/versions.env`](../scripts/versions.env) pins `ALPINE_BRANCH=edge`,
the public `dc-1-linux-kernel` commit (`KERNEL_COMMIT`, cleanly rebased linear
series on mainline `v7.4-rc6`), `KERNEL_VERSION`, and `SOURCE_DATE_EPOCH`.
Do not substitute floating branch tips to reproduce a release.

The three `plasma-*` recipes are Alpine's recipes plus DC-1 patches, versioned
`pkgrel` >= 100 so they win over Alpine's build of the same `pkgver`; when
Alpine bumps `pkgver`, rebase onto its recipe or the patch is lost. Every recipe or effective input change needs a
`pkgrel` bump: caches deliberately reuse unchanged `pkgver-pkgrel` APKs, and
releases refuse to replace an existing APK filename with different bytes.

## Build and export the rootfs

Run from the repository root. `work/` and `out/` are ignored build directories;
`out/` must be empty before running.

```sh
sh scripts/build-rootfs.sh --validate-only work/alpine out
sudo sh scripts/build-rootfs.sh work/alpine out
```

The first command validates recipe syntax and checks for forbidden inputs
offline. The second command bootstraps a verified Alpine `apk.static`, builds
the eight recipes inside a clean native aarch64 Alpine `abuild` chroot, assembles
a pure Alpine edge + OpenRC + Plasma Mobile rootfs, and exports:

- `jagar-rootfs.tar.gz` and `jagar-rootfs.ext4.zst` (ext4 label `jagar-root`);
- exact-version copies of the DC-1 APKs (`linux-dc1`, `linux-dc1-modules`,
  `dc1-base`, `dc1-audio`, `eudev`, `eudev-libs`, `eudev-openrc`,
  `eudev-hwids`, `eudev-dev`, `plasma-nm`, `plasma-keyboard`, `plasma-mobile`,
  `dc1-desktop`); all but `eudev-dev` must match the rootfs;
- kernel and DTB inputs under `boot/`;
- `FILES.tsv`, `PACKAGES.tsv`, `SOURCES`, `PROVENANCE`, and `SHA256SUMS`.

At this stage provenance says `flash_method=none`,
`boot_image_included=false`, and `deployable=rootfs-image-only`.
Before export, assembly checks the OpenRC services for first login, the
per-user D-Bus and audio links, and the SDDM autologin account. The installer
sets the owner's password and enables SSH during provisioning. Keep the
unprovisioned image off the network.

## Build the two boot images

[`installer/build.sh`](../installer/build.sh) builds both initramfs images.
Supplying `KERNEL_IMAGE` requires `KERNEL_DTB`; both installer and installed
system images carry the [dtbswap payload](../boot/dtbswap/README.md). Use the
kernel and matching DTB exported by the same rootfs build. For example, with
absolute paths to the standard exported filenames:

```sh
sudo env KERNEL_IMAGE="$(pwd)/out/boot/Image.gz" \
  KERNEL_DTB="$(pwd)/out/boot/mt8781-daylight-jagar.dtb" sh installer/build.sh
```

On Ubuntu with the CI stub toolchain, add
`DTBSWAP_LLVM=/usr/lib/llvm-19/bin/ DTBSWAP_LLD=/usr/bin/ld.lld-19`
to that `env` invocation. On Alpine the default LLVM 20 paths apply.

The kernel APK requires its exact-version `-modules` APK; both are exported
and included in the signed index. Gate A also compares module bytes and kmod
metadata against the rootfs. Optional docking drivers remain modules, while
the USB controller and recovery gadget stay built in.

When the rootfs ships kernel modules, also set `MODDIR` to its matching modules
directory as the workflow does. Only the explicit legacy gadget module
allowlist enters the installer ramdisk; dock modules stay on the rootfs.
Outputs are under `installer/out/`, including
`installer-boot.img` and `jagar-boot.img`. Downloaded inputs are cached in
`installer/dl/`; temporary staging lives in `installer/root/`. Alpine package
versions are resolved from the current signed edge index, so pinned source
commits alone do not reproduce identical boot images.
See the [installer implementation guide](../installer/README.md#building)
for input validation and firmware provenance.

The image contract is Android header v4, gzip-compressed DT swap payload,
legacy-frame LZ4 ramdisk, and the recorded nonzero 4096-byte AVB0 signature
page. `vendor_boot` is never built or flashed for DT delivery. Low-level packers
can produce images outside this contract; use the installer builder for release
images and preserve the workflow's payload and kernel-identity checks.

## Release assembly and verification

CI combines the rootfs export with both boot images, host helpers, and the
public APK signing key. Publishing runs sign `APKINDEX.tar.gz` using the CI-only
`DC1_APK_PRIVATE_KEY`, then write a final `SHA256SUMS` covering the release.
Pull requests upload an artifact without the signed index and receive no
signing secret. A default-branch push publishes `alpine-build-N` and updates
`alpine-latest`. See [release publication](releases.md) for manual tags and
reruns.

Release provenance changes to `flash_method=dc1-installer`,
`boot_image_included=true`, and `deployable=complete-installer-release`, with
the full release commit. CI proves that the kernel APK, rootfs kernel, and both
boot images contain the same kernel. The exported board DTB must also match
the APK byte for byte. Both embedded DTBs must match that export after the
packer reserves space in `/chosen` for LK's command line and initrd addresses.
Hardware acceptance is separate.
`hardware_verified=false` remains until the published install/update cycle is
tested and recorded in the [verification ledger](verification.md).

Run the [contribution validation gates](../CONTRIBUTING.md#validation-gates)
for local changes. Keep build outputs, signing material, device captures, and
credentials out of commits. Neither private repositories nor stock Android
firmware blobs are needed for this build.
