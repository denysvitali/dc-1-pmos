#!/usr/bin/env python3
"""Offline tests for Type-C status and the bounded DPCD read."""
import contextlib
import gzip
import importlib.util
import io
import os
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('dp_status', Path(__file__).with_name('dp-status.py'))
dp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dp)


class DisplayPortTests(unittest.TestCase):
    def test_hpd_without_aux(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            mode = root / 'bus/typec/devices/port0-partner.0/displayport'
            mode.mkdir(parents=True)
            (mode.parent / 'active').write_text('yes')
            (mode / 'pin_assignment').write_text('[C] D E')
            (mode / 'hpd').write_text('1')
            panel = root / 'class/drm/card1-DSI-1'
            panel.mkdir(parents=True)
            (panel / 'status').write_text('connected')
            config = root / 'config.gz'
            config.write_bytes(gzip.compress(b'CONFIG_DRM_DISPLAY_DP_AUX_CHARDEV=y\n'))
            with contextlib.redirect_stdout(io.StringIO()) as output:
                dp.inventory(root, config)
            self.assertIn('CHARDEV: enabled', output.getvalue())
            self.assertIn('HPD=1 (partner status only)', output.getvalue())
            self.assertIn('card1-DSI-1: connected', output.getvalue())
            self.assertIn('DPCD untested', output.getvalue())

    def test_capabilities_only(self):
        with patch.object(dp, 'os') as system, patch.object(dp, 'AUX_CLASS') as devices:
            (devices / 'drm_dp_aux0' / 'dev').read_text.return_value = '240:0\n'
            system.open.return_value = 7
            system.O_RDONLY, system.O_NOFOLLOW, system.O_NONBLOCK = os.O_RDONLY, os.O_NOFOLLOW, os.O_NONBLOCK
            system.major.return_value = 240
            system.minor.return_value = 0
            system.fstat.return_value.st_mode = stat.S_IFCHR
            system.pread.return_value = bytes([0x14, 0x1e, 0xc4])
            self.assertIn('max_lanes=4', dp.receiver_caps('drm_dp_aux0'))
            system.open.assert_called_once_with('/dev/drm_dp_aux0', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            system.pread.assert_called_once_with(7, 3, 0)
            system.close.assert_called_once_with(7)
            for invalid in (b'', b'\x14\x1e', bytes(3), b'\xff' * 3):
                system.pread.return_value = invalid
                with self.assertRaises(ValueError):
                    dp.receiver_caps('drm_dp_aux0')
            system.pread.reset_mock()
            system.minor.return_value = 1
            with self.assertRaisesRegex(ValueError, 'does not match'):
                dp.receiver_caps('drm_dp_aux0')
            system.pread.assert_not_called()

    def test_reject_paths(self):
        for name in ('/dev/drm_dp_aux0', '../sda', 'drm_dp_aux0/../x'):
            with self.assertRaises(ValueError):
                dp.receiver_caps(name)


if __name__ == '__main__':
    unittest.main()
