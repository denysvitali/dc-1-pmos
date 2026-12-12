#!/usr/bin/env python3
"""Offline release transactions: retention, retries, failure and alias ordering."""
import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('publish', Path(__file__).parents[1]/'publish-release.py')
m = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(m)
SHA = 'a'*40


class FakePublisher(m.Publisher):
    def __init__(self, directory, number=10, rolling_tag='alpine-latest', tag=None):
        tag = tag or f'alpine-build-{number}'
        super().__init__(directory, Path(directory)/'../notes.md', tag, SHA, number, rolling_tag=rolling_tag)
        self.releases, self.refs, self.calls = {}, {}, []
        self.fail_asset = None

    def api(self, path):
        if path.startswith('releases/tags/'):
            r = self.releases.get(path.split('/')[-1])
            return None if r is None else dict(r, assets=[
                {'name': name, 'state': 'uploaded', 'digest': 'sha256:' + hashlib.sha256(data).hexdigest()}
                for name, data in r['files'].items()
            ])
        sha = self.refs.get(path.split('/')[-1])
        return None if sha is None else {'object': {'type': 'commit', 'sha': sha}}

    def gh(self, *args, missing=False):
        args = tuple(map(str, args))
        self.calls.append(args)
        if args[0] == 'api':
            self.refs[self.rolling_tag] = self.sha
            return ''
        _, op, tag, *rest = args
        if op == 'create':
            self.releases[tag] = {'draft': True, 'target_commitish': self.sha, 'files': {}}
        elif op == 'upload':
            p = Path(rest[0])
            if p.name == self.fail_asset:
                raise RuntimeError('upload interrupted')
            self.releases[tag]['files'][p.name] = p.read_bytes()
        elif op == 'download':
            return self.releases[tag]['files'][rest[1]].decode()
        elif op == 'delete-asset':
            del self.releases[tag]['files'][rest[0]]
        elif op == 'edit':
            self.releases[tag]['draft'] = False
            self.refs.setdefault(tag, self.sha)
        else:
            raise AssertionError(args)
        return ''


class Releases(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.directory = self.root/'release'
        self.directory.mkdir()
        (self.root/'notes.md').write_text('notes')
        for n in ['APKINDEX.tar.gz','installer-boot.img','jagar-boot.img','kernel.apk']:
            (self.directory/n).write_text(n)
        (self.directory/'PROVENANCE').write_text(f'release_commit={SHA}\nrelease_tag=alpine-build-10\nbuild_number=10\n')
        self.sums()
        self.p = FakePublisher(self.directory)

    def sums(self):
        (self.directory/'SHA256SUMS').write_text(''.join(
            hashlib.sha256(p.read_bytes()).hexdigest()+'  '+p.name+'\n'
            for p in sorted(self.directory.iterdir()) if p.name != 'SHA256SUMS'))

    def test_retained_then_latest_and_manifest_last(self):
        self.p.retained()
        self.assertFalse(self.p.releases['alpine-build-10']['draft'])
        self.assertNotIn('alpine-latest', self.p.releases)
        self.p.rolling()
        self.assertEqual(self.p.releases['alpine-latest']['files'], self.p.releases['alpine-build-10']['files'])
        self.assertNotIn('latest', self.p.releases)
        uploads = [c for c in self.p.calls if c[:3] == ('release','upload','alpine-latest')]
        self.assertEqual([Path(c[3]).name for c in uploads[-2:]], ['APKINDEX.tar.gz', 'SHA256SUMS'])
        self.assertFalse(self.p.releases['alpine-latest']['draft'])

    def test_failed_package_upload_preserves_rolling_index_and_manifest(self):
        self.p.rolling()
        files = self.p.releases['alpine-latest']['files']
        old = dict(files)
        (self.directory/'kernel.apk').rename(self.directory/'new-kernel.apk')
        (self.directory/'APKINDEX.tar.gz').write_text('updated index')
        self.sums()
        other = FakePublisher(self.directory)
        other.releases, other.refs = self.p.releases, self.p.refs
        other.fail_asset = 'new-kernel.apk'
        with self.assertRaisesRegex(RuntimeError, 'interrupted'):
            other.rolling()
        for name in ('APKINDEX.tar.gz', 'SHA256SUMS', 'kernel.apk'):
            self.assertEqual(files[name], old[name])
        other.fail_asset = None
        other.calls.clear()
        other.rolling()
        changes = [(c[1], Path(c[3]).name) for c in other.calls
                   if c[1] in ('upload', 'delete-asset')]
        self.assertEqual(changes[-3:], [('upload', 'APKINDEX.tar.gz'),
                                        ('delete-asset', 'kernel.apk'), ('upload', 'SHA256SUMS')])
        self.assertEqual(files['SHA256SUMS'], (self.directory/'SHA256SUMS').read_bytes())

    def test_rolling_keeps_verified_apk_available_and_repairs_incomplete_upload(self):
        self.p.rolling()
        self.p.calls.clear()
        self.p.fail_asset = 'kernel.apk'
        self.p.rolling()
        files = self.p.releases['alpine-latest']['files']
        self.assertEqual(files['kernel.apk'], b'kernel.apk')
        self.p.fail_asset = None
        files['kernel.apk'] = b'incomplete'
        self.p.rolling()
        self.assertEqual(files['kernel.apk'], b'kernel.apk')

    def test_interrupted_initial_rolling_draft_resumes(self):
        self.p.fail_asset = 'PROVENANCE'
        with self.assertRaisesRegex(RuntimeError, 'interrupted'):
            self.p.rolling()
        draft = self.p.releases['alpine-latest']
        self.assertTrue(draft['draft'])
        self.assertNotIn('SHA256SUMS', draft['files'])
        draft['target_commitish'] = 'b'*40
        self.p.fail_asset = None
        with self.assertRaisesRegex(RuntimeError, 'cannot resume'):
            self.p.rolling()
        draft['target_commitish'] = SHA
        self.p.rolling()
        self.assertFalse(draft['draft'])
        self.assertEqual(draft['files']['SHA256SUMS'], (self.directory/'SHA256SUMS').read_bytes())

    def test_malformed_published_manifest_blocks_rolling_uploads(self):
        self.p.rolling()
        self.p.releases['alpine-latest']['files']['SHA256SUMS'] = b'bad  kernel.apk\n'
        self.p.calls.clear()
        with self.assertRaisesRegex(RuntimeError, 'invalid existing manifest'):
            self.p.rolling()
        self.assertTrue(all(c[:2] == ('release','download') for c in self.p.calls))

    def test_reject_legacy_and_overlapping_tags(self):
        for tag in ('build-10', 'latest', 'alpine-latest', 'dc1-v1..0', 'pmos-v1.lock'):
            with self.assertRaisesRegex(RuntimeError, 'invalid release tag'):
                FakePublisher(self.directory, tag=tag)
        for tag in ('latest', 'alpine-build-10', 'dc1-v1'):
            with self.assertRaisesRegex(RuntimeError, 'invalid rolling tag'):
                FakePublisher(self.directory, rolling_tag=tag)

    def test_manual_tags_are_retained_only(self):
        for tag in ('dc1-v1.2', 'pmos-v2'):
            (self.directory/'PROVENANCE').write_text(
                f'release_commit={SHA}\nrelease_tag={tag}\nbuild_number=10\n')
            self.sums()
            publisher = FakePublisher(self.directory, tag=tag)
            publisher.retained()
            self.assertFalse(publisher.releases[tag]['draft'])
            with self.assertRaisesRegex(RuntimeError, 'only numbered builds'):
                publisher.rolling()
            self.assertEqual(set(publisher.releases), {tag})

    def test_interrupted_draft_resumes_without_publication(self):
        self.p.fail_asset = 'installer-boot.img'
        with self.assertRaisesRegex(RuntimeError, 'interrupted'):
            self.p.retained()
        self.assertTrue(self.p.releases['alpine-build-10']['draft'])
        self.assertNotIn('alpine-latest', self.p.releases)
        self.p.fail_asset = None
        self.p.releases['alpine-build-10']['files']['stale.apk'] = b'old'
        self.p.retained()
        self.assertNotIn('stale.apk', self.p.releases['alpine-build-10']['files'])

    def test_published_rerun_does_no_writes(self):
        self.p.retained()
        self.p.calls.clear()
        self.p.retained()
        self.assertTrue(all(c[:2] == ('release','download') for c in self.p.calls))

    def test_published_version_never_replaced(self):
        self.p.retained()
        original = dict(self.p.releases['alpine-build-10']['files'])
        (self.directory/'jagar-boot.img').write_text('different')
        self.sums()
        other = FakePublisher(self.directory)
        other.releases, other.refs = self.p.releases, self.p.refs
        with self.assertRaisesRegex(RuntimeError, 'refusing to replace'):
            other.retained()
        self.assertEqual(original, other.releases['alpine-build-10']['files'])

    def test_existing_wrong_tag_commit_refused(self):
        self.p.refs['alpine-build-10'] = 'b'*40
        with self.assertRaisesRegex(RuntimeError, 'existing tag'):
            self.p.retained()
        self.assertFalse(self.p.calls)

    def test_older_run_cannot_roll_latest_back(self):
        self.p.releases['alpine-latest'] = {'draft': False, 'target_commitish': SHA,
                                            'files': {'PROVENANCE': b'build_number=11\n'}}
        self.p.rolling()
        self.assertTrue(all(c[:2] == ('release','download') for c in self.p.calls))

    def test_upgrade_latest_moves_tag_and_removes_obsolete_assets(self):
        self.p.retained()
        self.p.rolling()
        self.p.refs['alpine-latest'] = 'b'*40
        self.p.releases['alpine-latest']['files']['obsolete.apk'] = b'old'
        self.p.rolling()
        self.assertEqual(self.p.refs['alpine-latest'], SHA)
        self.assertNotIn('obsolete.apk', self.p.releases['alpine-latest']['files'])
        self.assertIn('alpine-build-10', self.p.releases)
        self.assertNotIn('latest', self.p.releases)

    def test_manifest_tampering_fails_before_network(self):
        (self.directory/'installer-boot.img').write_text('tampered')
        with self.assertRaisesRegex(RuntimeError, 'checksum mismatch'):
            FakePublisher(self.directory)

    def test_draft_lookup_falls_back_to_authenticated_listing(self):
        draft = {'tag_name': 'alpine-build-10', 'draft': True}
        with patch.object(self.p, 'gh', side_effect=[None, m.json.dumps([[draft]])]):
            self.assertEqual(m.Publisher.api(self.p, 'releases/tags/alpine-build-10'), draft)

    def test_network_error_is_not_treated_as_missing(self):
        failed = m.subprocess.CompletedProcess([], 1, '', 'HTTP 403 forbidden')
        with patch.object(m.subprocess, 'run', return_value=failed):
            with self.assertRaisesRegex(RuntimeError, '403'):
                m.Publisher.gh(self.p, 'api', 'anything', missing=True)
        failed.stderr = 'HTTP 404 not found'
        with patch.object(m.subprocess, 'run', return_value=failed):
            self.assertIsNone(m.Publisher.gh(self.p, 'api', 'anything', missing=True))


if __name__ == '__main__':
    unittest.main()
