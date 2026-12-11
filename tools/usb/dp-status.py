#!/usr/bin/env python3
"""Report Type-C and DRM state; optionally read one DP receiver capability header."""
import argparse
import gzip
import os
from pathlib import Path
import re
import stat


AUX_CLASS = Path('/sys/class/drm_dp_aux_dev')


def inventory(sysfs=Path('/sys'), config=Path('/proc/config.gz')):
    option = 'CONFIG_DRM_DISPLAY_DP_AUX_CHARDEV'
    try:
        with gzip.open(config, 'rt') as stream:
            state = 'enabled' if any(line.strip() == option + '=y' for line in stream) else 'disabled'
    except (OSError, EOFError):
        state = 'unknown'
    print(f'{option}: {state}')

    for mode in sorted(sysfs.glob('bus/typec/devices/port*-partner.*/displayport')):
        active = (mode.parent / 'active').read_text().strip()
        pins = (mode / 'pin_assignment').read_text().strip()
        hpd = (mode / 'hpd').read_text().strip()
        print(f'{mode.parent.name}: active={active} pins={pins} HPD={hpd} (partner status only)')

    for status in sorted(sysfs.glob('class/drm/card*-*/status')):
        print(f'{status.parent.name}: {status.read_text().strip()}')

    devices = sorted(sysfs.glob('class/drm_dp_aux_dev/drm_dp_aux[0-9]*'))
    for device in devices:
        print(f'{device.name}: {(device / "name").read_text().strip()}')
    if not devices:
        print('No DRM AUX device exposed; DPCD untested.')


def receiver_caps(name):
    if not re.fullmatch(r'drm_dp_aux[0-9]+', name):
        raise ValueError('expected a device name such as drm_dp_aux0')
    expected = (AUX_CLASS / name / 'dev').read_text().strip()
    descriptor = os.open('/dev/' + name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        device = os.fstat(descriptor)
        actual = f'{os.major(device.st_rdev)}:{os.minor(device.st_rdev)}'
        if not stat.S_ISCHR(device.st_mode) or actual != expected:
            raise ValueError('device does not match the registered DRM AUX interface')
        header = os.pread(descriptor, 3, 0)
    finally:
        os.close(descriptor)
    if len(header) != 3:
        raise ValueError('short DPCD capability read')
    revision, rate, lane_flags = header
    lanes = lane_flags & 0x1f
    if revision in (0, 0xff) or lanes not in (1, 2, 4):
        raise ValueError('invalid DPCD capability header')
    return f'DPCD revision=0x{revision:02x} max_link_rate_code=0x{rate:02x} max_lanes={lanes}'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--read', metavar='drm_dp_auxN', help='read DPCD offsets 0x000–0x002')
    args = parser.parse_args()
    try:
        if args.read is None:
            inventory()
        else:
            print(receiver_caps(args.read))
    except (OSError, ValueError) as error:
        parser.exit(1, f'{error}\n')
