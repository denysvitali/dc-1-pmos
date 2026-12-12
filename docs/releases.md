# Numbered installer releases

Each successful push build on `main` publishes a retained prerelease named
`alpine-build-N`, where N is GitHub's workflow run number, then refreshes
[the Vanilla Alpine channel](https://github.com/denysvitali/dc-1-pmos/releases/tag/alpine-latest).
The legacy postmarketOS tags `latest` and `build-N` stay untouched. See
[migration](installation.md#migrating-from-an-older-postmarketos-install-opt-in)
to opt in from postmarketOS.

Browse [all releases](https://github.com/denysvitali/dc-1-pmos/releases) and
choose an `alpine-build-N` release to install an earlier build. For example,
the installer URL for build 123 would be

```text
https://github.com/denysvitali/dc-1-pmos/releases/download/alpine-build-123/installer-boot.img
```

Follow the [installation guide](installation.md) and verify `SHA256SUMS`.
For a host installation, take all files from the same release. The published
on-device installer embeds its retained release tag, even when downloaded
from `alpine-latest`. It keeps downloading that build if the rolling channel
advances during installation. Local installer builds default to
`alpine-latest`. Set `DC1_RELEASE_TAG` to pin a local build to a published
release.

To keep the selected build, disable automatic upgrades before the first
scheduled check, at the first full hour the tablet is running in the default
runlevel.

```sh
sudo touch /var/lib/dc1/no-auto-update
```

Manual `apk upgrade` can still change the installation. Retained releases
preserve install images. Upstream Alpine edge repositories continue to change.

## Publication behavior

- Arm64 builds queue per ref. Verification can run immediately.
- Numbers may have gaps because pull requests, manual runs and failed builds
  also consume workflow run numbers. Rerunning a workflow keeps its number.
- The numbered release starts as a draft. Publication waits for every asset.
  A rerun can resume an interrupted draft for the same commit. The publisher
  refuses to replace a published release with different bytes. Start a new
  manual run without a custom tag to obtain a new number.
- After publishing the retained build, the publisher reuses existing APKs
  with matching remote SHA-256 digests and uploads the other assets to
  `alpine-latest` in parallel. Only then does it replace
  the signed APK index, remove obsolete files and upload `SHA256SUMS` last.
  During replacement, checksum verification can fail. Retry with one retained
  release if that happens.
- The `alpine-latest` Git tag follows the release commit. Numbered tags stay
  fixed. An older run cannot move the channel backwards.
- Manual `dc1-v*` and `pmos-v*` tags create retained releases only. A manual
  run without a custom tag uses `alpine-build-N` and updates `alpine-latest`
  only on the default branch.
- Pull requests receive workflow artifacts without the signed APK index.
  They never publish releases or use the production APK signing key.

Releases remain prereleases and record `hardware_verified=false` until the
exact artifacts pass hardware acceptance. CI success alone does not prove a
successful installation or boot.
