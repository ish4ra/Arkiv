"""Atomic Git-backed Sparkle feed publication. No keys or signing side effects."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import xml.etree.ElementTree as ET

FEED = 'https://raw.githubusercontent.com/ish4ra/Arkiv/updates/appcast.xml'
NS = 'http://www.andymatuschak.org/xml-namespaces/sparkle'


def feed_state(data):
    root = ET.fromstring(data)
    items = root.findall('./channel/item')
    if len(items) != 1:
        raise ValueError('Expected exactly one published update')
    version = items[0].findtext(f'{{{NS}}}version', '')
    if not version.isascii() or not version.isdecimal():
        raise ValueError('Invalid published version')
    enclosure = items[0].find('enclosure')
    expected = f'https://github.com/ish4ra/Arkiv/releases/download/dev-{version}/Arkiv-universal.zip'
    if enclosure is None or enclosure.get('url') != expected:
        raise ValueError('Feed must reference its immutable Universal release')
    return int(version), root.findtext('./channel/link') == FEED


def require_newer(version, previous):
    if not version.isascii() or not version.isdecimal():
        raise ValueError('Invalid candidate version')
    for data in previous:
        if int(version) <= feed_state(data)[0]:
            raise ValueError('Refusing a non-increasing published version')


def legacy_needs_migration(verified_current, verified_legacy):
    if verified_legacy is None:
        if verified_current is None:
            raise ValueError('Missing legacy feed without a verified recovery branch')
        return True  # Retry an interrupted one-time legacy asset replacement.
    return not feed_state(verified_legacy)[1]


def migrate_if_needed(needed, upload):
    if needed:
        upload()


def sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def stage_release_dmgs(build_dir):
    """Verify CI-built DMGs against their .sha256 files and stage clean release names.

    If neither DMG artifact was downloaded into build_dir (e.g. before the workflow
    downloads DMG artifacts into the publish job), return empty lists so ZIP updates
    still publish cleanly. If any DMG or checksum file is present, require both
    universal and arm64 DMGs and verify their SHA-256 digests fail-closed.
    """
    root = Path(build_dir)
    expected_files = [
        root / f'Arkiv-{arch}-development.dmg{suffix}'
        for arch in ('universal', 'arm64')
        for suffix in ('', '.sha256')
    ]
    if not any(path.exists() for path in expected_files):
        return [], {}
    staged = []
    digests = {}
    for arch in ('universal', 'arm64'):
        source = root / f'Arkiv-{arch}-development.dmg'
        checksum_file = root / f'Arkiv-{arch}-development.dmg.sha256'
        if not source.is_file() or not checksum_file.is_file():
            raise ValueError(f'Missing {arch} DMG or SHA-256 checksum in {root}')
        lines = [line.strip() for line in checksum_file.read_text(encoding='utf-8').splitlines() if line.strip()]
        if len(lines) != 1:
            raise ValueError(f'Invalid checksum file {checksum_file.name}')
        parts = lines[0].split()
        if len(parts) < 2 or parts[-1] != source.name or len(parts[0]) != 64:
            raise ValueError(f'Malformed checksum entry in {checksum_file.name}')
        expected = parts[0].lower()
        actual = sha256_file(source)
        if actual != expected:
            raise ValueError(f'SHA-256 mismatch for {source.name}: expected {expected}, got {actual}')
        target = root / f'Arkiv-{arch}.dmg'
        shutil.copy2(source, target)
        staged.append(target)
        digests[target.name] = actual
    return staged, digests


def build_release_notes(version, commit_sha, digests, repo='ish4ra/Arkiv'):
    """Build consistent, user-friendly release notes with install, Gatekeeper and SHA-256 details."""
    short_sha = commit_sha[:7]
    has_dmgs = 'Arkiv-universal.dmg' in digests and 'Arkiv-arm64.dmg' in digests
    lines = [
        f'**Arkiv Development Build {version}** · Universal (Apple Silicon & Intel) · macOS 13 or later',
        '',
        'Arkiv is a free, open-source native Swift & AppKit archive manager for macOS.',
        '',
        '## Downloads',
    ]
    if has_dmgs:
        lines.extend([
            '- **`Arkiv-universal.dmg`** — Recommended for **all Macs** (Apple Silicon M1–M4 and Intel).',
            '- **`Arkiv-arm64.dmg`** — Smaller installer for **Apple Silicon Macs only** (M1–M4).',
            '- **`Arkiv-universal.zip`** — Universal app archive (also used by Sparkle in-app updates).',
            '',
            '## Install',
            '1. Download **`Arkiv-universal.dmg`** (or **`Arkiv-arm64.dmg`** on Apple Silicon).',
            '2. Open the `.dmg` and drag **Arkiv.app** into **Applications**.',
        ])
    else:
        lines.extend([
            '- **`Arkiv-universal.zip`** — Universal app archive for **Apple Silicon (M1–M4) and Intel Macs** (also used by Sparkle in-app updates).',
            '',
            '## Install',
            '1. Download **`Arkiv-universal.zip`** below and unzip it.',
            '2. Move **Arkiv.app** into **Applications**.',
        ])
    lines.extend([
        '3. Open Arkiv once. Because builds are **ad-hoc signed and not Apple notarized**, macOS will ask for confirmation: open **System Settings → Privacy & Security** and click **Open Anyway** for Arkiv. You only need to do this once. **Do not disable Gatekeeper.**',
        '',
        'Already using Arkiv? Choose **Arkiv → Check for Updates…** instead.',
        '',
        '## SHA-256 Checksums',
    ])
    for filename in ('Arkiv-universal.dmg', 'Arkiv-arm64.dmg', 'Arkiv-universal.zip'):
        if filename in digests:
            lines.append(f'- `{filename}`: `{digests[filename]}`')
    lines.extend([
        '',
        '## Signing & Privacy',
        '- **Signing:** Ad-hoc signed, **not notarized** (no paid Apple Developer membership yet). In-app Sparkle updates are separately verified with this project\'s EdDSA key.',
        f'- **Privacy:** No accounts, no telemetry, no background services. See [PRIVACY.md](https://github.com/{repo}/blob/{commit_sha}/PRIVACY.md).',
        f'- **Security:** Report vulnerabilities privately via [SECURITY.md](https://github.com/{repo}/blob/{commit_sha}/SECURITY.md).',
        '',
        '## Licence & Source',
        f'Arkiv is **GPL-3.0-or-later** (bundled 7-Zip library is LGPL-2.1-or-later and replaceable). Built from commit [`{short_sha}`](https://github.com/{repo}/commit/{commit_sha}); full source is attached below.',
    ])
    return '\n'.join(lines) + '\n'


class FeedBranch:
    """Git plumbing leaves the main checkout intact; normal push rejects races.

    Existing unrelated trees are refused. Never delete the ref or force-push.
    The only published tree entry is the byte-identical signed appcast.
    """
    def __init__(self, cwd):
        self.cwd = cwd

    def git(self, *args, input=None):
        env = dict(os.environ, GIT_AUTHOR_NAME='Arkiv Update Publisher',
                   GIT_AUTHOR_EMAIL='updates@users.noreply.github.com',
                   GIT_COMMITTER_NAME='Arkiv Update Publisher',
                   GIT_COMMITTER_EMAIL='updates@users.noreply.github.com')
        return subprocess.check_output(['git', *args], cwd=self.cwd, input=input, env=env)

    def read(self):
        # Successful empty output means absent; network/auth failures raise.
        if not self.git('ls-remote', '--heads', 'origin', 'refs/heads/updates').strip():
            return None
        self.git('fetch', '--no-tags', 'origin', 'refs/heads/updates')
        parent = self.git('rev-parse', 'FETCH_HEAD').decode().strip()
        entries = self.git('ls-tree', parent).decode().splitlines()
        if len(entries) != 1 or not entries[0].startswith('100644 blob ') or not entries[0].endswith('\tappcast.xml'):
            raise ValueError('Refusing unrelated update branch contents')
        return parent, self.git('show', parent + ':appcast.xml')

    def advance(self, data, parent):
        blob = self.git('hash-object', '-w', '--stdin', input=data).decode().strip()
        tree = self.git('mktree', input=f'100644 blob {blob}\tappcast.xml\n'.encode()).decode().strip()
        args = ['commit-tree', tree]
        if parent: args += ['-p', parent]
        commit = self.git(*args, input=b'Publish signed Arkiv development appcast\n').decode().strip()
        self.git('push', 'origin', commit + ':refs/heads/updates')
        return commit


def publish_transaction(create_payload, verify_payload, advance_feed, migrate_legacy, verify_feed):
    create_payload()
    verify_payload()
    advance_feed()
    verify_feed()
    migrate_legacy()
