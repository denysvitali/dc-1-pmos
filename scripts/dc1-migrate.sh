#!/bin/sh
# dc1-migrate -- upgrade between Vanilla Alpine DC-1 releases, or back up and
# restore user data across a clean reflash (e.g. migrating from legacy dc-1-pmos).
#
# Usage:
#   dc1-migrate upgrade [--url-base URL]
#   dc1-migrate backup OUTPUT.tar.gz [--user NAME] [--skip-cache]
#   dc1-migrate restore INPUT.tar.gz [--user NAME] [--dry-run]
#
# Environment overrides (used by offline tests):
#   DC1_ROOT       Target root filesystem (default: /)
#   DC1_URL_BASE   Release base URL
#   DC1_APK        apk executable (default: apk)
#   DC1_CURL       curl executable (default: curl)
set -eu

ROOT=${DC1_ROOT:-/}
ROOT=${ROOT%/}
URL_BASE=${DC1_URL_BASE:-https://github.com/denysvitali/dc-1-pmos/releases/download/latest}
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
      Verify the DC-1 repository key against SHA256SUMS (refusing to overwrite
      a differing existing key), ensure Alpine edge + DC-1 repositories and
      OpenRC services are configured, run apk update/upgrade, and arm any
      updated kernel via dc1-boot-sync --deploy.

  backup OUTPUT.tar.gz [--user NAME] [--skip-cache]
      Archive user home data, NetworkManager Wi-Fi profiles, SSH host keys,
      and /var/lib/dc1 owner settings into a mode-0600 tarball before reflashing.

  restore INPUT.tar.gz [--user NAME] [--dry-run]
      Safely restore a backup archive created by `dc1-migrate backup` onto a
      fresh Vanilla Alpine DC-1 installation.
EOF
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
		msg "configured DC-1 repository ($repo_list)"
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

cmd_backup() {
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

	stage=$(mktemp -d)
	trap 'rm -rf -- "$stage"' EXIT

	mkdir -p "$stage/meta"
	printf 'format=dc1-migrate-v1\nuser=%s\n' "$user" > "$stage/meta/manifest"

	if [ -f "$ROOT/etc/hostname" ]; then
		cp -p "$ROOT/etc/hostname" "$stage/meta/hostname"
	fi

	if [ -d "$ROOT/etc/NetworkManager/system-connections" ]; then
		mkdir -p "$stage/nm"
		cp -a "$ROOT/etc/NetworkManager/system-connections/." "$stage/nm/" 2>/dev/null || true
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

	home_src="$ROOT/home/$user"
	if [ -d "$home_src" ]; then
		mkdir -p "$stage/home"
		if [ "$skip_cache" = yes ]; then
			(cd "$home_src" && tar --exclude='.cache' -cf - .) | (cd "$stage/home" && tar -xf -)
		else
			cp -a "$home_src/." "$stage/home/" 2>/dev/null || true
		fi
	fi

	umask 077
	(cd "$stage" && tar -czf - .) > "$output"
	chmod 0600 "$output"
	msg "wrote backup archive ($output) for user $user"
}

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
	backup) cmd_backup "$@" ;;
	restore) cmd_restore "$@" ;;
	-h|--help|help) usage ;;
	*) die "unknown command: $cmd" ;;
esac
