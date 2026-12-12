#!/usr/bin/env python3
"""Publish a retained build first, then advance the serialized rolling alias."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def fields(text):
    return dict(line.split('=', 1) for line in text.splitlines() if '=' in line)


class Publisher:
    def __init__(self, directory, notes, tag, sha, number, rolling_tag='alpine-latest'):
        self.directory, self.notes = Path(directory), Path(notes)
        self.tag, self.sha, self.number = tag, sha, number
        self.rolling_tag = rolling_tag
        require(
            re.fullmatch(r'(alpine-build-[1-9][0-9]*|(dc1|pmos)-v[A-Za-z0-9][A-Za-z0-9._-]*)', tag)
            and '..' not in tag and not tag.endswith(('.', '.lock')),
            'invalid release tag',
        )
        require(re.fullmatch(r'[0-9a-f]{40}', sha), 'invalid commit')
        require(number > 0, 'invalid build number')
        if tag.startswith('alpine-build-'):
            require(tag == f'alpine-build-{number}', 'build tag/number mismatch')
        require(rolling_tag == 'alpine-latest', 'invalid rolling tag')
        self.assets = sorted(p for p in self.directory.iterdir() if p.is_file())
        self.names = {p.name for p in self.assets}
        require({'SHA256SUMS', 'PROVENANCE', 'APKINDEX.tar.gz', 'installer-boot.img', 'jagar-boot.img'} <= self.names,
                'incomplete signed release')
        self.manifest = (self.directory/'SHA256SUMS').read_text()
        sums = {}
        for line in self.manifest.splitlines():
            digest, name = line.split()
            require(re.fullmatch(r'[0-9a-f]{64}', digest) and name in self.names and name not in sums,
                    'invalid manifest entry')
            sums[name] = digest
        require(set(sums) == self.names - {'SHA256SUMS'}, 'manifest coverage mismatch')
        self.sums = sums
        for p in self.assets:
            if p.name in sums:
                with p.open('rb') as stream:
                    require(hashlib.file_digest(stream, 'sha256').hexdigest() == sums[p.name],
                            'asset checksum mismatch: '+p.name)
        provenance = fields((self.directory/'PROVENANCE').read_text())
        require(provenance.get('release_commit') == sha and provenance.get('release_tag') == tag and
                provenance.get('build_number') == str(number), 'release identity mismatch')

    def gh(self, *args, missing=False):
        result = subprocess.run(['gh', *map(str, args)], capture_output=True, text=True)
        if missing and result.returncode and 'HTTP 404' in result.stderr:
            return None
        require(result.returncode == 0, result.stderr.strip() or 'gh failed')
        return result.stdout

    def api(self, endpoint):
        result = self.gh('api', 'repos/{owner}/{repo}/'+endpoint, missing=True)
        if result is not None:
            return json.loads(result)
        # GitHub's by-tag endpoint may omit unpublished drafts. Resume a
        # partially uploaded draft through the authenticated release listing.
        if endpoint.startswith('releases/tags/'):
            tag = endpoint.removeprefix('releases/tags/')
            pages = json.loads(self.gh('api', '--paginate', '--slurp',
                                      'repos/{owner}/{repo}/releases?per_page=100'))
            matches = [r for page in pages for r in page if r['tag_name'] == tag]
            require(len(matches) <= 1, 'ambiguous release tag')
            return matches[0] if matches else None
        return None

    def download(self, tag, name):
        return self.gh('release', 'download', tag, '--pattern', name, '--output', '-')

    def upload(self, tag, existing=()):
        # Avoid deleting a still-indexed APK during a rolling update. Only
        # reuse completed uploads whose remote digest matches the local file.
        reusable = {
            asset['name'] for asset in existing
            if asset['name'].endswith('.apk') and asset['name'] in self.sums
            and asset.get('state') == 'uploaded'
            and asset.get('digest') == 'sha256:' + self.sums[asset['name']]
        }
        # One gh upload per asset streams a single file; the two ~1 GB rootfs
        # images dominate publish time, so send several at once. Every
        # upload must succeed (list() re-raises the first failure) before the
        # signed index can advertise the new packages.
        paths = [p for p in self.assets if p.name not in ('APKINDEX.tar.gz', 'SHA256SUMS')
                 and p.name not in reusable]
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(lambda p: self.gh('release', 'upload', tag, p, '--clobber'), paths))
        # Keep obsolete APKs available until the new index replaces the old
        # one. The installer uses the checksum manifest as its commit point.
        self.gh('release', 'upload', tag, self.directory/'APKINDEX.tar.gz', '--clobber')
        self.prune(tag)
        self.gh('release', 'upload', tag, self.directory/'SHA256SUMS', '--clobber')

    def prune(self, tag):
        for asset in self.api('releases/tags/'+tag)['assets']:
            if asset['name'] not in self.names:
                self.gh('release', 'delete-asset', tag, asset['name'], '--yes')

    def retained(self):
        release = self.api('releases/tags/'+self.tag)
        ref = self.api('git/ref/tags/'+self.tag)
        if ref is not None:
            require(ref['object']['type'] == 'commit' and ref['object']['sha'] == self.sha,
                    'existing tag does not point directly to this commit')
        if release and not release['draft']:
            require(self.download(self.tag, 'SHA256SUMS') == self.manifest,
                    'published release differs; refusing to replace it (start a new workflow run)')
            require({a['name'] for a in release['assets']} == self.names, 'published asset set differs')
            require(ref is not None, 'published release tag missing')
            return
        if release:
            require(release['target_commitish'] == self.sha, 'draft belongs to another commit')
        else:
            self.gh('release', 'create', self.tag, '--draft', '--prerelease', '--latest=false',
                    '--target', self.sha, '--title', f'DC-1 {self.tag}', '--notes-file', self.notes)
        self.upload(self.tag)  # Only unpublished drafts are replaceable.
        require({a['name'] for a in self.api('releases/tags/'+self.tag)['assets']} == self.names,
                'uploaded asset set differs')
        require(self.download(self.tag, 'SHA256SUMS') == self.manifest, 'uploaded manifest differs')
        self.gh('release', 'edit', self.tag, '--draft=false', '--prerelease', '--latest=false',
                '--notes-file', self.notes)

    def rolling(self):
        require(self.tag == f'alpine-build-{self.number}', 'only numbered builds can update alpine-latest')
        rtag = self.rolling_tag
        release = self.api('releases/tags/' + rtag)
        if not release:
            self.gh('release', 'create', rtag, '--draft', '--prerelease', '--latest=false',
                    '--target', self.sha, '--title', f'DC-1 {rtag} build', '--notes-file', self.notes)
        elif release['draft']:
            # An interrupted first upload can lack both PROVENANCE and
            # SHA256SUMS. Only resume an unpublished draft for this commit.
            require(release['target_commitish'] == self.sha and self.api('git/ref/tags/' + rtag) is None,
                    'cannot resume rolling draft for another commit or existing tag')
        else:
            old = fields(self.download(rtag, 'PROVENANCE'))
            previous = old.get('build_number', '0')  # Migration from unnumbered releases.
            require(previous.isdigit(), f'invalid {rtag} build number')
            if int(previous) > self.number:
                print(f'Newer build already published; preserving {rtag}.')
                return
            # Check once more under the workflow's publishing serialization.
            with tempfile.TemporaryDirectory() as td:
                old_sums = Path(td)/'SHA256SUMS'
                old_sums.write_text(self.download(rtag, 'SHA256SUMS'))
                check = subprocess.run(['sh', str(Path(__file__).with_name('check-release-version-identity.sh')),
                                        str(self.directory), str(old_sums)], capture_output=True, text=True)
                print(check.stdout, end='')
                require(check.returncode == 0, check.stderr.strip() or 'release identity check failed')
        self.upload(rtag, release['assets'] if release else ())
        if self.api('git/ref/tags/' + rtag) is not None:
            self.gh('api', '--method', 'PATCH', 'repos/{owner}/{repo}/git/refs/tags/' + rtag,
                    '-f', 'sha='+self.sha, '-F', 'force=true')
        self.gh('release', 'edit', rtag, '--draft=false', '--prerelease', '--latest=false',
                '--target', self.sha, '--title', f'DC-1 {rtag} ({self.tag})', '--notes-file', self.notes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory')
    parser.add_argument('notes')
    parser.add_argument('--latest', action='store_true')
    parser.add_argument('--rolling-tag', default='alpine-latest')
    args = parser.parse_args()
    publisher = Publisher(args.directory, args.notes, os.environ['RELEASE_TAG'],
                          os.environ['GITHUB_SHA'], int(os.environ['GITHUB_RUN_NUMBER']),
                          rolling_tag=args.rolling_tag)
    publisher.retained()
    if args.latest:
        publisher.rolling()


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        # Job logs need authentication; an annotation is readable publicly.
        message = (str(error) or type(error).__name__).replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')
        if os.environ.get('GITHUB_ACTIONS') == 'true':
            print(f'::error title=Publish failed::{message}', flush=True)
        raise
