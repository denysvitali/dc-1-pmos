#!/bin/sh
# apk trigger for kernel upgrades: deploy the matching boot image to the
# inactive A/B slot and arm it. Best-effort -- a failure here (no network,
# download error) must not break the apk transaction; the boot-time
# dc1-boot-sync oneshot retries on the next boot.
set -u

libexec="${DC1_LIBEXEC:-/usr/libexec}"

kernel=0
for path in "$@"; do
	case "$path" in
		/boot/vmlinuz*|/usr/share/kernel/*) kernel=1 ;;
	esac
done

# apk has historically invoked this trigger with no args on a kernel
# upgrade. Keep that as a kernel deploy so we cannot silently drop the
# A/B arming path.
if [ $# -eq 0 ]; then
	kernel=1
fi

if [ "$kernel" -eq 1 ]; then
	exec "$libexec/dc1-boot-sync" --deploy
fi
exit 0
