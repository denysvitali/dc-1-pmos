#!/bin/sh
# apk trigger for kernel upgrades: deploy the matching boot image to the
# inactive A/B slot and arm it. Best-effort -- a failure here must not break
# the apk transaction; the boot-time dc1-boot-sync service retries on next boot.
set -u

libexec="${DC1_LIBEXEC:-/usr/libexec}"

kernel=0
for path in "$@"; do
	case "$path" in
		/boot/vmlinuz*|/usr/share/kernel/*) kernel=1 ;;
	esac
done

if [ $# -eq 0 ]; then
	kernel=1
fi

if [ "$kernel" -eq 1 ]; then
	exec "$libexec/dc1-boot-sync" --deploy
fi
exit 0
