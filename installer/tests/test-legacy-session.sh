#!/bin/sh
# Exercise only the OS guard, without invoking the privileged legacy scripts.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

for action in install remove; do
	script="$here/../../scripts/plasma-mobile-$action.sh"
	# Stop at the root check and replace the OS file with our fixture.
	grep -q 'id -u' "$script"
	sed -e '/id -u/,$d' -e 's|/etc/os-release|./os-release|' "$script" >guard
	for id in alpine unknown; do
		printf 'ID=%s\nID_LIKE=postmarketos\n' "$id" >os-release
		if sh guard 2>err; then
			echo "$action accepted $id" >&2
			exit 1
		fi
		grep -q 'legacy postmarketOS only' err
	done
	rm -f os-release
	if sh guard 2>err; then
		echo "$action accepted missing os-release" >&2
		exit 1
	fi
	for id in postmarketos '"postmarketos"' "'postmarketos'"; do
		printf 'ID=%s\n' "$id" >os-release
		sh guard
	done
done

echo "Legacy session helpers require postmarketOS"
