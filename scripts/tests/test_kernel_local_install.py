#!/usr/bin/env python3
"""Offline refusal checks for local kernel image inspection."""
import gzip
import io
import importlib.util
from pathlib import Path
import struct
import json
import tempfile
import tarfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location('local_install', Path(__file__).parents[1]/'kernel-local-install.py')
local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(local)


def fixture():
    kernel = b'Linux version 7.2-test-build\0' + bytes(128)
    payload = bytearray(96)
    payload[56:60] = b'ARM\x64'
    payload[80:84] = b'\xd0\x0d\xfe\xed'
    struct.pack_into('<4I', payload, 64, 80, 16, 96, len(kernel))
    payload += kernel
    compressed = gzip.compress(payload)
    ramdisk = b'\x02\x21\x4c\x18ramdisk'
    header = bytearray(4096)
    struct.pack_into('<8s4I', header, 0, b'ANDROID!', len(compressed), len(ramdisk), 0x1800017B, 1584)
    struct.pack_into('<I', header, 40, 4)
    struct.pack_into('<I', header, 1580, 4096)
    pad = lambda b: b + bytes((-len(b)) % 4096)
    return bytes(header)+pad(compressed)+pad(ramdisk)+b'AVB0'+bytes(4092), kernel


class LocalKernelTests(unittest.TestCase):
    def test_openrc_refused_before_preparing_local_install(self):
        for action in ('install', 'install-release', 'check-host'):
            args = [] if action == 'check-host' else ['repo', 'kernel.apk', 'keys']
            with self.subTest(action=action), patch.object(local.sys, 'argv', ['tool', action, *args]), \
                    patch.object(Path, 'is_dir', return_value=False), \
                    patch.object(Path, 'mkdir') as mkdir, patch.object(local, 'devices') as devices:
                with self.assertRaisesRegex(RuntimeError, 'requires systemd'):
                    local.main()
                mkdir.assert_not_called()
                devices.assert_not_called()

    def release_fixture(self, root, fields=None):
        apk = root/'kernel.apk'
        apk.write_bytes(b'archive')
        index = root/'APKINDEX.tar.gz'
        index.write_bytes(b'index')
        entry = dict(P=local.PACKAGE, V='1-r1', A='aarch64', S='7', C='Q1expected')
        entry.update(fields or {})
        text = ''.join(key+':'+value+'\n' for key, value in entry.items())
        def member(path, name):
            if path == index:
                return text.encode()
            return ('pkgname = '+local.PACKAGE+'\npkgver = 1-r1\n').encode()
        return apk, index, text, member

    def test_release_index_authentication_precedes_package_integrity_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk, index, _, member = self.release_fixture(root)
            with patch.object(local, 'member', side_effect=member), \
                    patch.object(local, 'control_checksum', return_value='Q1expected'), \
                    patch.object(local, 'run') as run:
                repository = local.release_repository(index, [apk], root/'keys')
            calls = [call.args for call in run.call_args_list]
            self.assertEqual(calls, [
                ('apk', '--keys-dir', str(root/'keys'), 'verify', str(index)),
                ('apk', '--allow-untrusted', 'verify', str(apk)),
            ])
            self.assertEqual(repository.read_text(), index.as_uri()+'\n')

    def test_release_refuses_untrusted_index_before_reading_metadata(self):
        with patch.object(local, 'run', side_effect=RuntimeError('untrusted signature')), \
                patch.object(local, 'member') as member:
            with self.assertRaisesRegex(RuntimeError, 'untrusted signature'):
                local.release_repository(Path('index'), [], Path('keys'))
            member.assert_not_called()

    def test_release_refuses_mismatched_identity_size_and_control(self):
        for fields in ({'P': 'other'}, {'V': '2-r1'}, {'A': 'x86_64'},
                       {'S': '8'}, {'C': 'Q1wrong'}):
            with self.subTest(fields=fields), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                apk, index, _, member = self.release_fixture(root, fields)
                with patch.object(local, 'member', side_effect=member), \
                        patch.object(local, 'control_checksum', return_value='Q1expected'), \
                        patch.object(local, 'run') as run:
                    with self.assertRaisesRegex(RuntimeError, 'does not authenticate'):
                        local.release_repository(index, [apk], root/'keys')
                    self.assertEqual(run.call_count, 1)
                    self.assertFalse((root/'repositories').exists())

    def test_release_refuses_duplicate_entries_fields_and_damaged_payload(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk, index, text, member = self.release_fixture(root)
            for bad in (text+'\n'+text, text+'P:other\n', 'malformed\n'):
                with patch.object(local, 'member', return_value=bad.encode()), \
                        patch.object(local, 'run'):
                    with self.assertRaises(RuntimeError):
                        local.release_repository(index, [apk], root/'keys')
            with patch.object(local, 'member', side_effect=member), \
                    patch.object(local, 'control_checksum', return_value='Q1expected'), \
                    patch.object(local, 'run', side_effect=[None, RuntimeError('bad datahash')]):
                with self.assertRaisesRegex(RuntimeError, 'bad datahash'):
                    local.release_repository(index, [apk], root/'keys')
            self.assertFalse((root/'repositories').exists())

    def test_release_install_uses_exact_repository_versions_without_untrusted_flag(self):
        def member(path, name):
            if name.endswith('kernel.release'):
                return b'7.2-test\n'
            name = local.MODULES_PACKAGE if path.name == 'modules.apk' else local.PACKAGE
            return ('pkgname = '+name+'\npkgver = 1-r1\n').encode()
        with patch.object(local, 'run') as run, patch.object(local, 'member', side_effect=member):
            local.install_apk(Path('kernel.apk'), Path('keys'), modules=Path('modules.apk'),
                              repository=Path('repositories'))
        calls = [call.args for call in run.call_args_list]
        self.assertEqual(calls[0][-3:], ('add', local.PACKAGE+'=1-r1', local.MODULES_PACKAGE+'=1-r1'))
        self.assertIn('--no-network', calls[0])
        self.assertIn('--repositories-file', calls[0])
        self.assertFalse(any('--allow-untrusted' in call for call in calls))

    def test_matching_modules_refuses_missing_or_wrong_package(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            kernel = root / 'kernel.apk'
            modules = root / (local.MODULES_PACKAGE + '-1-r1.apk')

            def package(path, info):
                with tarfile.open(path, 'w:gz') as archive:
                    data = info.encode()
                    entry = tarfile.TarInfo('.PKGINFO')
                    entry.size = len(data)
                    archive.addfile(entry, io.BytesIO(data))

            package(kernel, 'depend = ' + local.MODULES_PACKAGE + '=1-r1\n')
            with self.assertRaisesRegex(RuntimeError, 'missing matching modules'):
                local.matching_modules(kernel)
            package(modules, 'pkgname = other\npkgver = 1-r1\narch = aarch64\n')
            with self.assertRaisesRegex(RuntimeError, 'wrong modules'):
                local.matching_modules(kernel)
            package(modules, 'pkgname = ' + local.MODULES_PACKAGE + '\npkgver = 1-r1\narch = aarch64\n')
            self.assertEqual(local.matching_modules(kernel), modules)
            package(kernel, 'pkgname = ' + local.PACKAGE + '\n')
            self.assertIsNone(local.matching_modules(kernel))

    def test_split_install_is_one_apk_transaction(self):
        with patch.object(local, 'run') as run, patch.object(local, 'member', return_value=b'7.2-test\n'):
            local.install_apk(Path('kernel.apk'), Path('keys'), modules=Path('modules.apk'))
        calls = [call.args for call in run.call_args_list]
        self.assertEqual(calls[0], ('apk', '--keys-dir', 'keys', '--scripts=no',
                                    'add', 'kernel.apk', 'modules.apk'))
        self.assertEqual(calls[1][-2:], ('del', local.MODULES_PACKAGE))
        self.assertEqual(calls[2], ('depmod', '-a', '7.2-test'))

    def test_valid_image(self):
        image, kernel = fixture()
        payload, offset, ramdisk, signature, end = local.unpack(image)
        self.assertEqual(payload[offset:], kernel)
        self.assertEqual(end, len(image))
        self.assertEqual(local.banner(kernel), 'Linux version 7.2-test-build')

    def test_truncated_image(self):
        image, _ = fixture()
        with self.assertRaises(RuntimeError):
            local.unpack(image[:-1])

    def test_boot_read_preserves_padding_and_footer(self):
        image, _ = fixture()
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)/'boot'
            target.write_bytes(image)
            self.assertEqual(local.boot_read(target), image)
            padded = image + bytes(65536-len(image)-64) + b'AVBf' + bytes(60)
            target.write_bytes(padded)
            self.assertEqual(local.boot_read(target), padded)
            changed = bytearray(padded)
            changed[-1] = 1
            target.write_bytes(changed)
            self.assertNotEqual(local.boot_read(target), padded)

    def test_boot_read_refuses_truncated_or_oversized_target(self):
        image, _ = fixture()
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)/'boot'
            target.write_bytes(image[:-1])
            with self.assertRaisesRegex(RuntimeError, 'truncated or oversized'):
                local.boot_read(target)
            target.write_bytes(image)
            with target.open('r+b') as stream:
                stream.truncate(64*1024*1024+1)
            with self.assertRaisesRegex(RuntimeError, 'truncated or oversized'):
                local.boot_read(target)

    def test_header_and_signature_refusals(self):
        image, _ = fixture()
        for offset in (0, 20, 40, 1580, len(image)-4096):
            corrupt = bytearray(image)
            corrupt[offset] ^= 255
            with self.subTest(offset=offset), self.assertRaises(RuntimeError):
                local.unpack(corrupt)

    def test_non_dtbswap_refused(self):
        image, _ = fixture()
        data = bytearray(image)
        k = struct.unpack_from('<I', data, 8)[0]
        payload = bytearray(gzip.decompress(data[4096:4096+k]))
        struct.pack_into('<I', payload, 72, len(payload)+1)
        compressed = gzip.compress(payload)
        struct.pack_into('<I', data, 8, len(compressed))
        data[4096:8192] = compressed+bytes(4096-len(compressed))
        with self.assertRaises(RuntimeError):
            local.unpack(data)

    def test_ambiguous_banner_refused(self):
        with self.assertRaises(RuntimeError):
            local.banner(b'Linux version 7.2-one\0Linux version 7.2-two\0')

    def test_identical_banner_and_format_string(self):
        self.assertEqual(local.banner(b'Linux version 7.2-one\0Linux version 7.2-one\0Linux version %s (%s)\0'),
                         'Linux version 7.2-one')

    def test_module_does_not_satisfy_builtin(self):
        with self.assertRaises(RuntimeError):
            local.check_config(b'CONFIG_MMC_MTK=m\n', 'CONFIG_MMC_MTK=y\n')
        local.check_config(b'CONFIG_MMC_MTK=y\n', 'CONFIG_MMC_MTK=y\n')

    def test_embedded_ramdisk_modules_refused(self):
        responses = [SimpleNamespace(stdout=b'cpio data'), SimpleNamespace(stdout=b'lib/modules/driver.ko.zst\n')]
        with patch.object(local.subprocess, 'run', side_effect=responses):
            with self.assertRaises(RuntimeError):
                local.check_ramdisk_modules(b'ramdisk')


class ConfirmationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.directory = self.root/'transaction'
        self.directory.mkdir()
        image, kernel = fixture()
        (self.root/'boot_b').write_bytes(image)
        (self.root/'vmlinuz').write_bytes(gzip.compress(kernel))
        (self.root/'version').write_text(local.banner(kernel))
        (self.root/'boot_id').write_text('new-boot')
        (self.root/'filesystems').write_text('ext4\nvfat\nexfat\n')
        (self.root/'mmc0').mkdir()
        (self.directory/'previous.apk').write_bytes(b'old package')
        self.state = dict(directory=str(self.directory), target='b', old_banner='Linux version 7.1-old',
                          new_banner=local.banner(kernel), boot_id='previous-boot',
                          kernel_sha256=local.sha(kernel), previous_sha256=local.sha(b'old package'))
        self.pending = self.root/'pending.json'
        self.pending.write_text(json.dumps(self.state))
        mapping = {'/proc/version': self.root/'version',
                   '/proc/sys/kernel/random/boot_id': self.root/'boot_id',
                   '/proc/filesystems': self.root/'filesystems',
                   '/sys/class/mmc_host/mmc0': self.root/'mmc0',
                   '/var/lib/dc1/no-auto-update': self.root/'no-auto-update',
                   '/boot/vmlinuz': self.root/'vmlinuz'}
        for name, value in [('BASE', self.root), ('STATE', self.pending),
                            ('Path', lambda p: mapping.get(str(p), Path(p)))]:
            p = patch.object(local, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.run = patch.object(local, 'run').start()
        patch.object(local, 'print', create=True).start()
        self.install = patch.object(local, 'install_apk').start()
        patch.object(local.os, 'sync').start()
        patch.object(local, 'devices', return_value={'boot_b': self.root/'boot_b'}).start()
        patch.object(local, 'slot_status', return_value=('b', {}, '')).start()
        self.addCleanup(patch.stopall)

    def test_candidate_confirmed_after_identity_checks(self):
        local.confirm()
        self.run.assert_called_once_with('dc1-slotctl', 'mark-successful', 'b')
        self.install.assert_not_called()
        self.assertFalse(self.pending.exists())

    def test_wrong_installed_image_never_marks_successful(self):
        (self.root/'vmlinuz').write_bytes(gzip.compress(b'other kernel'))
        with self.assertRaises(RuntimeError):
            local.confirm()
        self.run.assert_not_called()
        self.assertTrue(self.pending.exists())

    def test_failed_card_mount_never_marks_successful(self):
        with patch.object(local, 'check_card', side_effect=RuntimeError('mount failed')):
            with self.assertRaises(RuntimeError):
                local.confirm()
        self.run.assert_not_called()
        self.assertTrue(self.pending.exists())

    def test_confirmation_refuses_same_boot(self):
        (self.root/'boot_id').write_text('previous-boot')
        with self.assertRaises(RuntimeError):
            local.confirm()
        self.run.assert_not_called()
        self.install.assert_not_called()


    def test_fallback_restores_only_verified_backup(self):
        (self.root/'version').write_text(self.state['old_banner'])
        local.confirm()
        self.install.assert_called_once_with(self.directory/'previous.apk', self.directory/'keys', rollback=True)
        self.run.assert_not_called()
        self.assertTrue((self.root/'no-auto-update').exists())

    def test_modified_rollback_refused(self):
        (self.root/'version').write_text(self.state['old_banner'])
        (self.directory/'previous.apk').write_bytes(b'changed')
        with self.assertRaises(RuntimeError):
            local.confirm()
        self.install.assert_not_called()

    def test_split_fallback_restores_verified_pair(self):
        (self.root/'version').write_text(self.state['old_banner'])
        (self.directory/'previous-modules.apk').write_bytes(b'old modules')
        self.state.update(split_modules=True, previous_modules_sha256=local.sha(b'old modules'))
        self.pending.write_text(json.dumps(self.state))
        local.confirm()
        self.install.assert_called_once_with(self.directory/'previous.apk', self.directory/'keys',
                                             rollback=True, modules=self.directory/'previous-modules.apk',
                                             remove_modules_world=False)

    def test_split_fallback_refuses_modified_modules(self):
        (self.root/'version').write_text(self.state['old_banner'])
        (self.directory/'previous-modules.apk').write_bytes(b'changed')
        self.state.update(split_modules=True, previous_modules_sha256=local.sha(b'old modules'))
        self.pending.write_text(json.dumps(self.state))
        with self.assertRaisesRegex(RuntimeError, 'rollback modules'):
            local.confirm()
        self.install.assert_not_called()
        self.assertTrue(self.pending.exists())

    def test_split_fallback_to_legacy_kernel(self):
        (self.root/'version').write_text(self.state['old_banner'])
        self.state.update(split_modules=True, previous_modules_sha256=None)
        self.pending.write_text(json.dumps(self.state))
        local.confirm()
        self.install.assert_called_once_with(self.directory/'previous.apk', self.directory/'keys',
                                             rollback=True, modules=None, remove_modules_world=True)

    def test_wrong_modules_never_marks_successful(self):
        self.state.update(split_modules=True, modules_checksum='expected')
        self.pending.write_text(json.dumps(self.state))
        with patch.object(local, 'installed_package_checksum', return_value='other'):
            with self.assertRaisesRegex(RuntimeError, 'installed modules'):
                local.confirm()
        self.run.assert_not_called()
        self.assertTrue(self.pending.exists())


class CardMountTests(unittest.TestCase):
    def test_readonly_mount_options(self):
        for filesystem, options in [('vfat', 'ro'), ('ext4', 'ro,noload')]:
            with self.subTest(filesystem=filesystem):
                directory = tempfile.mkdtemp()
                responses = [SimpleNamespace(returncode=0, stdout='/dev/mmcblk0p1\n'),
                             SimpleNamespace(returncode=1, stdout='')]
                with patch.object(local.subprocess, 'run', side_effect=responses), \
                        patch.object(local.tempfile, 'mkdtemp', return_value=directory), \
                        patch.object(local, 'run') as run:
                    result = local.check_card(dict(uuid='test', filesystem=filesystem))
                    self.assertIn('mount passed', result)
                    self.assertEqual(run.call_args_list[0].args,
                                     ('mount', '-t', filesystem, '-o', options, '/dev/mmcblk0p1', directory))
                    self.assertEqual(run.call_args_list[1].args, ('umount', directory))
                self.assertFalse(Path(directory).exists())

    def test_absent_card_skips_without_mount(self):
        with patch.object(local.subprocess, 'run', return_value=SimpleNamespace(returncode=2, stdout='')), \
                patch.object(local, 'run') as run:
            self.assertIn('skipped', local.check_card(dict(uuid='test', filesystem='vfat')))
            run.assert_not_called()

if __name__ == '__main__':
    unittest.main()
