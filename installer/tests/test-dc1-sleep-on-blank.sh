#!/bin/sh
# Fake-sysfs tests never call systemctl or touch device power state.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HELPER="$HERE/../../aports/dc1-base/dc1-sleep-on-blank"
python3 "$HERE/test-dc1-sleep-on-blank.py" "$HELPER"
