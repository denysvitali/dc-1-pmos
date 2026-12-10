#!/bin/sh
# Run every offline installer test. No root, no device, no network.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
rc=0
# Syntax gate first: a typo in any installer script fails fast here.
for s in "$HERE"/../build.sh "$HERE"/../src/*.sh "$HERE"/../src/*.script \
         "$HERE"/../src/system/*.sh "$HERE"/../host/*.sh "$HERE"/*.sh; do
	sh -n "$s" || { echo "SYNTAX ERROR: $s"; exit 1; }
done
# Job logs are not public, so in GitHub Actions a failing test also emits an
# annotation carrying the tail of its output (readable through the API).
out=$(mktemp)
trap 'rm -f "$out"' EXIT
for t in "$HERE"/test-*.sh; do
	echo "==== $(basename "$t") ===="
	if ! sh "$t" >"$out" 2>&1; then
		rc=1
		if [ -n "${GITHUB_ACTIONS:-}" ]; then
			printf '::error title=%s failed::%s\n' "$(basename "$t")" \
				"$(tail -n 15 "$out" | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
		fi
	fi
	cat "$out"
	echo
done
[ "$rc" -eq 0 ] && echo "ALL INSTALLER TESTS PASSED" || echo "INSTALLER TESTS FAILED"
exit "$rc"
