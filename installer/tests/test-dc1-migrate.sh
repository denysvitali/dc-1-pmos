#!/bin/sh
# Offline regression tests for scripts/dc1-migrate.sh (upgrade, opt-in, backup, restore).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
script="$here/../../scripts/dc1-migrate.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

fail() { echo "test-dc1-migrate FAILED: $*" >&2; exit 1; }

cmp -s "$script" "$here/../../aports/dc1-base/dc1-migrate" ||
	fail "standalone and packaged migration scripts differ"

# 1. Backup and restore round-trip across fake rootfs trees.
src="$tmp/src-root"
dst="$tmp/dst-root"
mkdir -p "$src/etc/NetworkManager/system-connections" "$src/etc/ssh" \
	"$src/var/lib/dc1" "$src/home/alice/.config" "$src/home/alice/.cache"
printf 'alice:x:1000:1000::/home/alice:/bin/sh\n' > "$src/etc/passwd"
printf 'dc1-old\n' > "$src/etc/hostname"
printf '[wifi]\nssid=HomeNet\n' > "$src/etc/NetworkManager/system-connections/wifi.nmconnection"
printf 'PRIVATE-KEY\n' > "$src/etc/ssh/ssh_host_ed25519_key"
printf 'PUBLIC-KEY\n' > "$src/etc/ssh/ssh_host_ed25519_key.pub"
printf 'floor=812\n' > "$src/var/lib/dc1/gpu-freq.conf"
printf '1\n' > "$src/var/lib/dc1/no-auto-update"
printf 'hello\n' > "$src/home/alice/.config/app.conf"
printf 'junk\n' > "$src/home/alice/.cache/blob"
ln -s .config/app.conf "$src/home/alice/config-link"

archive="$tmp/backup.tar.gz"
DC1_ROOT="$src" sh "$script" backup "$archive" --skip-cache >/dev/null
[ -f "$archive" ] || fail "backup did not create archive"
mode=$(stat -c %a "$archive")
[ "$mode" = "600" ] || fail "backup archive mode is $mode, expected 600"

mkdir -p "$dst/etc" "$dst/home/bob"
printf 'bob:x:1000:1000::/home/bob:/bin/sh\n' > "$dst/etc/passwd"

DC1_ROOT="$dst" sh "$script" restore "$archive" --dry-run >/dev/null
[ ! -e "$dst/var/lib/dc1/gpu-freq.conf" ] || fail "dry-run wrote files"

DC1_ROOT="$dst" sh "$script" restore "$archive" >/dev/null
grep -qx 'floor=812' "$dst/var/lib/dc1/gpu-freq.conf" || fail "gpu-freq.conf not restored"
grep -qx '1' "$dst/var/lib/dc1/no-auto-update" || fail "no-auto-update not restored"
grep -qx 'ssid=HomeNet' "$dst/etc/NetworkManager/system-connections/wifi.nmconnection" ||
	fail "NetworkManager profile not restored"
[ "$(stat -c %a "$dst/etc/NetworkManager/system-connections/wifi.nmconnection")" = "600" ] ||
	fail "NetworkManager profile not chmod 600"
grep -qx 'PRIVATE-KEY' "$dst/etc/ssh/ssh_host_ed25519_key" || fail "SSH host key not restored"
[ "$(stat -c %a "$dst/etc/ssh/ssh_host_ed25519_key")" = "600" ] || fail "SSH key mode not 600"
grep -qx 'hello' "$dst/home/bob/.config/app.conf" || fail "home config not restored"
[ "$(readlink "$dst/home/bob/config-link")" = .config/app.conf ] || fail "home link dereferenced"
[ ! -e "$dst/home/bob/.cache/blob" ] || fail "--skip-cache included .cache"

# Back up the full home without copying it into the staging directory.
DC1_ROOT="$src" sh "$script" backup "$archive" >/dev/null
DC1_ROOT="$dst" sh "$script" restore "$archive" >/dev/null
grep -qx 'junk' "$dst/home/bob/.cache/blob" || fail "full backup skipped .cache"
if DC1_ROOT="$src" sh "$script" backup "$src/home/alice/.config/self.tar.gz" >/dev/null 2>&1; then
	fail "accepted output inside the home being archived"
fi
mkdir -p "$tmp/no-home/etc"
cp "$src/etc/passwd" "$tmp/no-home/etc/passwd"
if DC1_ROOT="$tmp/no-home" sh "$script" backup "$archive" >/dev/null 2>&1; then
	fail "reported success without a home directory"
fi

# 2. Path traversal archive must be rejected fail-closed.
evil="$tmp/evil.tar.gz"
python3 - "$evil" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as tf:
    data = b"pwn"
    info = tarfile.TarInfo("../escape.txt")
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
PY
if DC1_ROOT="$dst" sh "$script" restore "$evil" >/dev/null 2>&1; then
	fail "accepted path-traversal backup archive"
fi

# 3. Mock release for upgrade & opt-in tests.
release="$tmp/release"
mkdir -p "$release"
printf 'TEST-PUBLIC-KEY\n' > "$release/dc1-apk.rsa.pub"
printf 'FAKE-INSTALLER-IMAGE\n' > "$release/installer-boot.img"
(cd "$release" && sha256sum dc1-apk.rsa.pub installer-boot.img > SHA256SUMS)

fake_curl="$tmp/fake-curl"
cat > "$fake_curl" <<EOF
#!/bin/sh
echo called >> "$tmp/curl.log"
out=""
while [ "\$#" -gt 0 ]; do
	case "\$1" in
		-o) out=\$2; shift 2 ;;
		-*) shift ;;
		*) url=\$1; shift ;;
	esac
done
cp "$release/\$(basename "\$url")" "\$out"
EOF
fake_apk="$tmp/fake-apk"
cat > "$fake_apk" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/apk.log"
EOF
chmod +x "$fake_curl" "$fake_apk"

# 4. Upgrade on Vanilla Alpine verifies key checksum and refuses differing keys.
upg="$tmp/upg-root"
mkdir -p "$upg/etc"
printf 'ID=alpine\n' > "$upg/etc/os-release"
for pending in "$upg/var/lib/dc1/local-kernel/pending.json" "$upg/run/dc1-boot-sync.pending"; do
	mkdir -p "$(dirname "$pending")"
	touch "$pending"
	if DC1_ROOT="$upg" DC1_CURL="$fake_curl" DC1_APK="$fake_apk" sh "$script" upgrade >/dev/null 2>&1; then
		fail "upgraded with pending kernel switch ($pending)"
	fi
	rm "$pending"
done
[ ! -e "$tmp/curl.log" ] && [ ! -e "$tmp/apk.log" ] && [ ! -e "$upg/etc/apk" ] ||
	fail "pending transaction check ran too late"

DC1_ROOT="$upg" DC1_CURL="$fake_curl" DC1_APK="$fake_apk" DC1_URL_BASE="https://example.invalid/alpine-latest" \
	sh "$script" upgrade >/dev/null
cmp -s "$upg/etc/apk/keys/dc1-apk.rsa.pub" "$release/dc1-apk.rsa.pub" || fail "key not installed"
grep -qx 'https://example.invalid/alpine-latest/APKINDEX.tar.gz' "$upg/etc/apk/repositories.d/dc1.list" ||
	fail "repo list not written"
grep -qx 'update' "$tmp/apk.log" || fail "apk update not run"
grep -qx 'upgrade' "$tmp/apk.log" || fail "apk upgrade not run"

printf 'DIFFERENT-KEY\n' > "$upg/etc/apk/keys/dc1-apk.rsa.pub"
if DC1_ROOT="$upg" DC1_CURL="$fake_curl" DC1_APK="$fake_apk" DC1_URL_BASE="https://example.invalid/alpine-latest" \
	sh "$script" upgrade >/dev/null 2>&1; then
	fail "overwrote differing existing key"
fi

# 5. Legacy postmarketOS install MUST be rejected by `upgrade` (no automatic cutover).
pmos="$tmp/pmos-root"
cp -a "$src" "$pmos"
printf 'ID=postmarketos\n' > "$pmos/etc/os-release"
if DC1_ROOT="$pmos" DC1_CURL="$fake_curl" DC1_APK="$fake_apk" DC1_URL_BASE="https://example.invalid/alpine-latest" \
	sh "$script" upgrade >/dev/null 2>&1; then
	fail "upgrade must refuse legacy postmarketOS installs"
fi
[ ! -e "$pmos/etc/apk/repositories.d/dc1.list" ] || fail "legacy pmOS got dc1.list written"

# 6. `opt-in` refuses unless explicitly confirmed (`yes` or `--accept`).
opt_out="$tmp/opt-out"
if printf 'no\n' | DC1_ROOT="$pmos" DC1_CURL="$fake_curl" DC1_URL_BASE="https://example.invalid/alpine-latest" \
	sh "$script" opt-in --output-dir "$opt_out" >/dev/null 2>&1; then
	fail "opt-in proceeded without explicit yes"
fi
[ ! -e "$pmos/var/lib/dc1/vanilla-alpine-opt-in" ] || fail "rejected opt-in wrote marker"

# 7. A failed copy, archiver or compressor must leave the previous backup intact.
mkdir -p "$opt_out" "$tmp/fail-copy" "$tmp/fail-tar" "$tmp/broken-gzip"
cp "$archive" "$opt_out/dc1-backup.tar.gz"
cat > "$tmp/fail-copy/cp" <<EOF
#!/bin/sh
case "\$2" in */NetworkManager/system-connections/.) exit 1 ;; esac
exec "$(command -v cp)" "\$@"
EOF
cat > "$tmp/fail-tar/tar" <<EOF
#!/bin/sh
"$(command -v tar)" "\$@"
exit 1
EOF
cat > "$tmp/broken-gzip/tar" <<'EOF'
#!/bin/sh
printf 'incomplete' > "$2"
EOF
chmod +x "$tmp/fail-copy/cp" "$tmp/fail-tar/tar" "$tmp/broken-gzip/tar"
for fault in fail-copy fail-tar broken-gzip; do
	if PATH="$tmp/$fault:$PATH" DC1_ROOT="$pmos" DC1_CURL="$fake_curl" \
		sh "$script" opt-in --output-dir "$opt_out" --accept >/dev/null 2>&1; then
		fail "ignored backup failure ($fault)"
	fi
	cmp -s "$archive" "$opt_out/dc1-backup.tar.gz" || fail "lost previous backup ($fault)"
	[ -z "$(find "$opt_out" -name '.dc1-backup.*')" ] || fail "left partial backup ($fault)"
	[ ! -e "$opt_out/SHA256SUMS" ] || fail "downloaded after backup failure ($fault)"
	[ ! -e "$pmos/var/lib/dc1/vanilla-alpine-opt-in" ] || fail "recorded failed opt-in ($fault)"
done

# 8. Only record opt-in after verifying the installer.
cp "$release/installer-boot.img" "$tmp/good-image"
printf 'corrupt\n' > "$release/installer-boot.img"
if DC1_ROOT="$pmos" DC1_CURL="$fake_curl" sh "$script" opt-in --output-dir "$opt_out" --accept >/dev/null 2>&1; then
	fail "accepted installer checksum mismatch"
fi
[ ! -e "$pmos/var/lib/dc1/vanilla-alpine-opt-in" ] || fail "recorded opt-in before verifying installer"
[ ! -e "$opt_out/installer-boot.img" ] || fail "published corrupt installer"
cp "$tmp/good-image" "$release/installer-boot.img"

# 9. `opt-in --accept` records marker, creates backup, and verifies installer-boot.img.
DC1_ROOT="$pmos" DC1_CURL="$fake_curl" DC1_URL_BASE="https://example.invalid/alpine-latest" \
	sh "$script" opt-in --output-dir "$opt_out" --accept >/dev/null
grep -qx 'opted_in=yes' "$pmos/var/lib/dc1/vanilla-alpine-opt-in" || fail "opt-in marker missing"
[ -f "$opt_out/dc1-backup.tar.gz" ] || fail "opt-in did not create backup"
cmp -s "$opt_out/installer-boot.img" "$release/installer-boot.img" || fail "opt-in did not verify installer-boot.img"

echo "test-dc1-migrate: all checks passed"
