#!/bin/sh
# dc1-migrate -- upgrade between Vanilla Alpine DC-1 releases, or opt in to
# migrate from a legacy postmarketOS (dc-1-pmos) install with backup/restore.
#
# Usage:
#   dc1-migrate upgrade [--url-base URL]
#   dc1-migrate opt-in [--output-dir DIR] [--user NAME] [--skip-cache] [--accept]
#   dc1-migrate backup OUTPUT.tar.gz [--user NAME] [--skip-cache]
#   dc1-migrate restore INPUT.tar.gz [--user NAME] [--dry-run]
#
# Existing postmarketOS users remain on the untouched `latest` release channel
# and are never migrated automatically. Moving to Vanilla Alpine requires
# explicit opt-in via `dc1-migrate opt-in` (or flashing `alpine-latest`).
set -eu

ROOT=${DC1_ROOT:-/}
ROOT=${ROOT%/}
URL_BASE=${DC1_URL_BASE:-https://github.com/denysvitali/dc-1-pmos/releases/download/alpine-latest}
APK_BIN=${DC1_APK:-apk}
CURL_BIN=${DC1_CURL:-curl}
REPO_URL="$URL_BASE/APKINDEX.tar.gz"
KEY_NAME="dc1-apk.rsa.pub"

msg() { printf 'dc1-migrate: %s\n' "$*"; }
die() { printf 'dc1-migrate: ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
usage: dc1-migrate <command> [options]

Commands:
  upgrade [--url-base URL]
      Upgrade an installed Vanilla Alpine DC-1 system against the `alpine-latest`
      channel. Refuses to run on legacy postmarketOS installs (use `opt-in`).

  opt-in [--output-dir DIR] [--user NAME] [--skip-cache] [--accept]
      Interactive opt-in wizard to migrate from legacy postmarketOS (`latest`)
      to Vanilla Alpine (`alpine-latest`). Requires explicit confirmation,
      writes a mode-0600 backup archive, downloads and SHA-256 verifies the
      Vanilla Alpine `installer-boot.img`, and prints the flashing steps.
      Never writes partitions automatically.

  backup OUTPUT.tar.gz [--user NAME] [--skip-cache]
      Archive user home data, NetworkManager Wi-Fi profiles, SSH host keys,
      and /var/lib/dc1 owner settings into a mode-0600 tarball before reflashing.
      Choose a destination outside the home directory being archived.

  restore INPUT.tar.gz [--user NAME] [--dry-run]
      Safely restore a backup archive created by `dc1-migrate backup` onto a
      fresh Vanilla Alpine DC-1 installation.
EOF
}

is_legacy_pmos() {
	if [ -f "$ROOT/etc/apk/repositories.d/dc1-pmos.list" ]; then
		return 0
	fi
	if [ -f "$ROOT/etc/os-release" ] && grep -qi 'postmarketos' "$ROOT/etc/os-release"; then
		return 0
	fi
	if [ -f "$ROOT/lib/apk/db/installed" ] && grep -qx 'P:device-daylight-jagar' "$ROOT/lib/apk/db/installed"; then
		return 0
	fi
	return 1
}

sums_digest() {
	file=$1
	target=$2
	hits=$(awk -v n="$target" '{ f=$2; sub(/^\*/, "", f); if (f == n) print $1 }' "$file")
	[ -n "$hits" ] || return 1
	[ "$(printf '%s\n' "$hits" | wc -l)" -eq 1 ] || return 1
	case "$hits" in *[!0-9a-f]*) return 1 ;; esac
	[ "${#hits}" -eq 64 ] || return 1
	printf '%s\n' "$hits"
}

detect_user() {
	passwd="$ROOT/etc/passwd"
	[ -f "$passwd" ] || die "missing $passwd"
	found=$(awk -F: '$3 >= 1000 && $3 < 65534 { print $1 }' "$passwd")
	count=$(printf '%s\n' "$found" | grep -c . || true)
	[ "$count" -eq 1 ] || die "could not auto-detect unique regular user (pass --user NAME)"
	printf '%s\n' "$found"
}

user_uid_gid() {
	user=$1
	passwd="$ROOT/etc/passwd"
	line=$(awk -F: -v u="$user" '$1 == u { print $3 ":" $4; exit }' "$passwd")
	[ -n "$line" ] || die "user not found in $passwd: $user"
	printf '%s\n' "$line"
}

cmd_upgrade() {
	if [ -e "$ROOT/var/lib/dc1/local-kernel/pending.json" ] || [ -e "$ROOT/run/dc1-boot-sync.pending" ]; then
		die "kernel switch pending; finish it before upgrading"
	fi

	while [ "$#" -gt 0 ]; do
		case "$1" in
			--url-base)
				[ "$#" -ge 2 ] || die "--url-base requires an argument"
				URL_BASE=$2
				REPO_URL="$URL_BASE/APKINDEX.tar.gz"
				shift 2
				;;
			*) die "unknown upgrade option: $1" ;;
		esac
	done

	if is_legacy_pmos; then
		die "detected legacy postmarketOS install; refusing to mix Vanilla Alpine repos automatically. Existing installs stay untouched on 'latest'. Run 'dc1-migrate opt-in' to explicitly accept and prepare migration to Vanilla Alpine."
	fi

	tmp=$(mktemp -d)
	trap 'rm -rf -- "$tmp"' EXIT

	msg "fetching release checksums from $URL_BASE"
	"$CURL_BIN" -fsSL -o "$tmp/SHA256SUMS" "$URL_BASE/SHA256SUMS" ||
		die "failed to download SHA256SUMS"
	want_key=$(sums_digest "$tmp/SHA256SUMS" "$KEY_NAME") ||
		die "missing or invalid $KEY_NAME digest in SHA256SUMS"

	"$CURL_BIN" -fsSL -o "$tmp/$KEY_NAME" "$URL_BASE/$KEY_NAME" ||
		die "failed to download $KEY_NAME"
	got_key=$(sha256sum "$tmp/$KEY_NAME" | awk '{ print $1 }')
	[ "$got_key" = "$want_key" ] ||
		die "$KEY_NAME checksum mismatch (expected $want_key, got $got_key)"

	key_dest="$ROOT/etc/apk/keys/$KEY_NAME"
	mkdir -p "$ROOT/etc/apk/keys" "$ROOT/etc/apk/repositories.d"
	if [ -f "$key_dest" ]; then
		if ! cmp -s "$key_dest" "$tmp/$KEY_NAME"; then
			die "existing $key_dest differs from release key; refusing to overwrite"
		fi
		msg "repository key verified ($key_dest)"
	else
		cp "$tmp/$KEY_NAME" "$key_dest"
		chmod 0644 "$key_dest"
		msg "installed verified repository key ($key_dest)"
	fi

	repo_list="$ROOT/etc/apk/repositories.d/dc1.list"
	if [ -f "$repo_list" ]; then
		if ! grep -qxF "$REPO_URL" "$repo_list"; then
			die "existing $repo_list differs from $REPO_URL; refusing to overwrite"
		fi
	else
		printf '%s\n' "$REPO_URL" > "$repo_list"
		chmod 0644 "$repo_list"
		msg "configured DC-1 Vanilla Alpine repository ($repo_list)"
	fi

	msg "upgrading packages via $APK_BIN"
	"$APK_BIN" update
	"$APK_BIN" upgrade

	if command -v rc-update >/dev/null 2>&1 && [ -z "$ROOT" ]; then
		for svc in dc1-display-gate dc1-gpu dc1-usb-gadget; do
			[ -x "/etc/init.d/$svc" ] && rc-update add "$svc" boot 2>/dev/null || true
		done
		for svc in dc1-audio dc1-bluetooth dc1-frontlight dc1-screen-backlight \
			dc1-battery-state dc1-rtcsync dc1-boot-sync; do
			[ -x "/etc/init.d/$svc" ] && rc-update add "$svc" default 2>/dev/null || true
		done
	fi

	if [ -x "$ROOT/usr/libexec/dc1-boot-sync" ] && [ -z "$ROOT" ]; then
		msg "checking A/B boot slot sync"
		"$ROOT/usr/libexec/dc1-boot-sync" --deploy ||
			msg "boot-sync deferred; it will retry on next boot"
	fi

	msg "upgrade complete"
}

cmd_opt_in() {
	out_dir="/tmp/dc1-vanilla-alpine-migration"
	user=""
	skip_cache=yes
	accept=no
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--output-dir)
				[ "$#" -ge 2 ] || die "--output-dir requires an argument"
				out_dir=$2; shift 2 ;;
			--user)
				[ "$#" -ge 2 ] || die "--user requires an argument"
				user=$2; shift 2 ;;
			--include-cache) skip_cache=no; shift ;;
			--skip-cache) skip_cache=yes; shift ;;
			--accept) accept=yes; shift ;;
			--url-base)
				[ "$#" -ge 2 ] || die "--url-base requires an argument"
				URL_BASE=$2; shift 2 ;;
			*) die "unknown opt-in option: $1" ;;
		esac
	done

	cat <<'EOF'
=== Daylight DC-1: Opt-In Migration to Vanilla Alpine Linux ===
This prepares a clean migration from legacy postmarketOS (systemd + GNOME Mobile)
to pure Vanilla Alpine Linux (OpenRC + Plasma Mobile 6.8 + Linux 7.4) on the
`alpine-latest` channel.

- Your existing installation is NOT modified unless you choose to proceed.
- Installing Vanilla Alpine erases `userdata`; this wizard backs up your home
  files, Wi-Fi profiles, SSH host keys, and /var/lib/dc1 preferences first,
  and downloads + verifies `installer-boot.img` from `alpine-latest`.
- Nothing is flashed automatically.
EOF

	if [ "$accept" != yes ]; then
		printf "Type 'yes' to accept migrating to Vanilla Alpine: "
		read -r reply || reply=""
		if [ "$reply" != "yes" ]; then
			die "migration not accepted; exiting with no changes"
		fi
	fi

	umask 077
	mkdir -p "$out_dir"

	backup_file="$out_dir/dc1-backup.tar.gz"
	set -- "$backup_file"
	[ -z "$user" ] || set -- "$@" --user "$user"
	[ "$skip_cache" = no ] || set -- "$@" --skip-cache
	cmd_backup "$@"

	msg "downloading and verifying Vanilla Alpine installer from $URL_BASE"
	tmp=$(mktemp -d "$out_dir/.dc1-installer.XXXXXX")
	trap 'rm -rf -- "$tmp"' EXIT
	"$CURL_BIN" -fsSL -o "$tmp/SHA256SUMS" "$URL_BASE/SHA256SUMS" ||
		die "failed to download SHA256SUMS from $URL_BASE"
	want_img=$(sums_digest "$tmp/SHA256SUMS" "installer-boot.img") ||
		die "missing installer-boot.img digest in SHA256SUMS"
	"$CURL_BIN" -fsSL -o "$tmp/installer-boot.img" "$URL_BASE/installer-boot.img" ||
		die "failed to download installer-boot.img"
	got_img=$(sha256sum "$tmp/installer-boot.img" | awk '{ print $1 }')
	[ "$got_img" = "$want_img" ] ||
		die "installer-boot.img checksum mismatch (expected $want_img, got $got_img)"

	mv -fT -- "$tmp/SHA256SUMS" "$out_dir/SHA256SUMS"
	mv -fT -- "$tmp/installer-boot.img" "$out_dir/installer-boot.img"
	mkdir -p "$ROOT/var/lib/dc1"
	printf 'opted_in=yes\nchannel=alpine-latest\n' > "$ROOT/var/lib/dc1/vanilla-alpine-opt-in"
	msg "opt-in complete! Files staged in $out_dir:"
	msg "  1. Copy $backup_file and $out_dir/installer-boot.img off the tablet and verify both copies before erasing userdata."
	msg "  2. Reboot into fastboot: sudo dc1-reboot-fastboot"
	msg "  3. On your host computer:"
	msg "       fastboot flash boot_a installer-boot.img"
	msg "       fastboot set_active a"
	msg "       fastboot reboot"
	msg "  4. Complete the touchscreen installer (it installs Vanilla Alpine from alpine-latest)."
	msg "  5. On your fresh Vanilla Alpine install, restore your data:"
	msg "       sudo dc1-migrate restore /path/to/dc1-backup.tar.gz"
}

cmd_backup() (
	[ "$#" -ge 1 ] || die "backup requires OUTPUT.tar.gz"
	output=$1
	shift
	user=""
	skip_cache=no
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--user)
				[ "$#" -ge 2 ] || die "--user requires an argument"
				user=$2; shift 2 ;;
			--skip-cache) skip_cache=yes; shift ;;
			*) die "unknown backup option: $1" ;;
		esac
	done
	[ -n "$user" ] || user=$(detect_user)
	user_uid_gid "$user" >/dev/null

	home_src=$(CDPATH= cd -P "$ROOT/home/$user" && pwd -P) ||
		die "cannot access home directory for $user"
	[ ! -e "$output" ] || [ -f "$output" ] || die "expected a regular file at $output"
	output_dir=$(CDPATH= cd -P "$(dirname -- "$output")" && pwd -P) ||
		die "cannot access destination for $output"
	case "$output_dir/" in
		"$home_src/"*) die "choose a backup destination outside $home_src" ;;
	esac

	umask 077
	stage=$(mktemp -d)
	partial=""
	trap 'rm -rf -- "$stage"; if [ -n "$partial" ]; then rm -f -- "$partial"; fi' EXIT

	mkdir -p "$stage/meta"
	printf 'format=dc1-migrate-v1\nuser=%s\n' "$user" > "$stage/meta/manifest"

	if [ -f "$ROOT/etc/hostname" ]; then
		cp -p "$ROOT/etc/hostname" "$stage/meta/hostname"
	fi

	if [ -d "$ROOT/etc/NetworkManager/system-connections" ]; then
		mkdir -p "$stage/nm"
		cp -a "$ROOT/etc/NetworkManager/system-connections/." "$stage/nm/"
	fi

	mkdir -p "$stage/ssh"
	for key in "$ROOT"/etc/ssh/ssh_host_*; do
		[ -f "$key" ] || continue
		cp -p "$key" "$stage/ssh/"
	done

	mkdir -p "$stage/dc1-state"
	for item in no-auto-update no-charging-mode enable-auto-suspend gpu-freq.conf; do
		[ -f "$ROOT/var/lib/dc1/$item" ] || continue
		cp -p "$ROOT/var/lib/dc1/$item" "$stage/dc1-state/"
	done

	# The trailing /. follows only the staging link. Stream the v1 home tree
	# directly into tar, preserving links inside it without a copy in /tmp.
	ln -s "$home_src" "$stage/home"
	partial=$(mktemp "$output_dir/.dc1-backup.XXXXXX")
	set -- ./meta ./ssh ./dc1-state ./home/.
	[ ! -d "$stage/nm" ] || set -- "$@" ./nm
	[ "$skip_cache" = no ] || set -- --exclude='.cache' "$@"
	(cd "$stage" && tar -czf "$partial" "$@")
	gzip -t "$partial"
	chmod 0600 "$partial"
	mv -fT -- "$partial" "$output"
	partial=""
	msg "wrote backup archive ($output) for user $user"
)

validate_tar_paths() {
	archive=$1
	entries=$(tar -tzf "$archive") || die "invalid tar archive: $archive"
	printf '%s\n' "$entries" | while IFS= read -r entry; do
		case "$entry" in
			/*|..|../*|*/..|*/../*)
				die "refusing unsafe archive path: $entry" ;;
		esac
	done
}

cmd_restore() {
	[ "$#" -ge 1 ] || die "restore requires INPUT.tar.gz"
	input=$1
	shift
	[ -f "$input" ] || die "backup archive not found: $input"
	user=""
	dry_run=no
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--user)
				[ "$#" -ge 2 ] || die "--user requires an argument"
				user=$2; shift 2 ;;
			--dry-run) dry_run=yes; shift ;;
			*) die "unknown restore option: $1" ;;
		esac
	done

	validate_tar_paths "$input"
	stage=$(mktemp -d)
	trap 'rm -rf -- "$stage"' EXIT
	tar -xzf "$input" -C "$stage"

	[ -f "$stage/meta/manifest" ] || die "archive is not a dc1-migrate backup (missing meta/manifest)"
	grep -qx 'format=dc1-migrate-v1' "$stage/meta/manifest" ||
		die "unsupported backup format"

	[ -n "$user" ] || user=$(detect_user)
	ug=$(user_uid_gid "$user")

	if [ "$dry_run" = yes ]; then
		msg "dry-run: would restore backup into ${ROOT:-/} for user $user ($ug)"
		[ -d "$stage/nm" ] && msg "  - NetworkManager profiles"
		[ -d "$stage/ssh" ] && msg "  - SSH host keys"
		[ -d "$stage/dc1-state" ] && msg "  - /var/lib/dc1 settings"
		[ -d "$stage/home" ] && msg "  - /home/$user"
		return 0
	fi

	if [ -d "$stage/nm" ] && [ -n "$(ls -A "$stage/nm" 2>/dev/null)" ]; then
		mkdir -p "$ROOT/etc/NetworkManager/system-connections"
		cp -a "$stage/nm/." "$ROOT/etc/NetworkManager/system-connections/"
		chmod 0600 "$ROOT"/etc/NetworkManager/system-connections/* 2>/dev/null || true
		msg "restored NetworkManager profiles"
	fi

	if [ -d "$stage/ssh" ] && [ -n "$(ls -A "$stage/ssh" 2>/dev/null)" ]; then
		mkdir -p "$ROOT/etc/ssh"
		for key in "$stage"/ssh/ssh_host_*; do
			[ -f "$key" ] || continue
			base=$(basename "$key")
			cp -p "$key" "$ROOT/etc/ssh/$base"
			case "$base" in
				*.pub) chmod 0644 "$ROOT/etc/ssh/$base" ;;
				*) chmod 0600 "$ROOT/etc/ssh/$base" ;;
			esac
		done
		msg "restored SSH host keys"
	fi

	if [ -d "$stage/dc1-state" ] && [ -n "$(ls -A "$stage/dc1-state" 2>/dev/null)" ]; then
		mkdir -p "$ROOT/var/lib/dc1"
		cp -p "$stage"/dc1-state/* "$ROOT/var/lib/dc1/"
		msg "restored /var/lib/dc1 owner settings"
	fi

	if [ -d "$stage/home" ] && [ -n "$(ls -A "$stage/home" 2>/dev/null)" ]; then
		mkdir -p "$ROOT/home/$user"
		cp -a "$stage/home/." "$ROOT/home/$user/"
		if [ "$(id -u)" -eq 0 ]; then
			chown -R "$ug" "$ROOT/home/$user"
		fi
		msg "restored /home/$user"
	fi

	msg "restore complete"
}

[ "$#" -ge 1 ] || { usage >&2; exit 2; }
cmd=$1
shift
case "$cmd" in
	upgrade) cmd_upgrade "$@" ;;
	opt-in) cmd_opt_in "$@" ;;
	backup) cmd_backup "$@" ;;
	restore) cmd_restore "$@" ;;
	-h|--help|help) usage ;;
	*) die "unknown command: $cmd" ;;
esac
