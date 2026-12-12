#!/bin/sh
# Only test the expiry predicate. Never change a live task's scheduler.
set -eu
base=$(CDPATH= cd -- "$(dirname -- "$0")/../../aports/dc1-base" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/expiry.c" <<'EOF'
#define main daemon_main
#include "dc1-launch-boost.c"
#undef main
#include <assert.h>

int main(void)
{
	struct boost b = { .launched = 123, .leader_start = 500, .since = 525 };
	/* Delayed exec, PID reuse, unreadable stat, unrelated older process. */
	assert(boost_candidate(&b, 123, 500, 550));
	assert(!boost_candidate(&b, 123, 530, 550));
	assert(!boost_candidate(&b, 123, 0, 550));
	assert(!boost_candidate(&b, 124, 500, 550));
	/* Newly created threads up to the next boost. */
	assert(boost_candidate(&b, 124, 525, 550));
	assert(boost_candidate(&b, 125, 549, 550));
	assert(!boost_candidate(&b, 126, 550, 550));
	assert(boost_candidate(&b, 123, 500, 525));
	return 0;
}
EOF
${CC:-cc} -Wall -Wextra -Werror -I"$base" -o "$tmp/expiry" "$tmp/expiry.c"
"$tmp/expiry"
echo "Launch boost expiry tests passed"
