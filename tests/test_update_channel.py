"""Publication transactions use a real local Git remote; HTTP is injected."""
import contextlib
import io
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODULE = ROOT / 'scripts/update_channel.py'


class ChannelTests(unittest.TestCase):
    def setUp(self):
        self.assertTrue(MODULE.exists(), 'Atomic update branch publisher is missing')
        self.api = runpy.run_path(str(MODULE))

    def test_monotonic_and_migration_policy(self):
        feed = self.api['feed_state']
        xml = b'<rss><channel><item><sparkle:version xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">12801</sparkle:version><enclosure url="https://github.com/ish4ra/Arkiv/releases/download/dev-12801/Arkiv-universal.zip"/></item></channel></rss>'
        self.assertEqual(feed(xml), (12801, False))
        migrated = xml.replace(b'<channel>', b'<channel><link>' + self.api['FEED'].encode() + b'</link>')
        self.assertEqual(feed(migrated), (12801, True))
        for candidate in ['12801', '12701']:
            with self.assertRaises(ValueError): self.api['require_newer'](candidate, [xml])
        self.api['require_newer']('12901', [xml, migrated])
        with self.assertRaises(ValueError): feed(xml.replace(b'dev-12801/', b'dev-999/'))

    def test_missing_legacy_asset_recovers_only_with_verified_branch(self):
        policy = self.api.get('legacy_needs_migration')
        self.assertIsNotNone(policy, 'Missing migration recovery policy')
        with self.assertRaises(ValueError): policy(None, None)
        self.assertTrue(policy(b'verified branch bytes', None))

    def test_migrated_legacy_is_never_uploaded_again(self):
        xml = b'<rss><channel><link>' + self.api['FEED'].encode() + b'</link><item><sparkle:version xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">12901</sparkle:version><enclosure url="https://github.com/ish4ra/Arkiv/releases/download/dev-12901/Arkiv-universal.zip"/></item></channel></rss>'
        uploads = []
        needed = self.api['legacy_needs_migration'](xml, xml)
        self.api['migrate_if_needed'](needed, lambda: uploads.append('upload'))
        self.assertEqual(uploads, [])
        needed = self.api['legacy_needs_migration'](xml, None)
        self.api['migrate_if_needed'](needed, lambda: uploads.append('upload'))
        self.assertEqual(uploads, ['upload'])

    def test_payload_failure_never_advances_either_feed(self):
        calls = []
        def unavailable():
            calls.append('verify payload')
            raise ValueError('unavailable')
        with self.assertRaises(ValueError):
            self.api['publish_transaction'](lambda: calls.append('release'), unavailable,
                lambda: calls.append('branch'), lambda: calls.append('legacy'), lambda: calls.append('check'))
        self.assertEqual(calls, ['release', 'verify payload'])

    def test_branch_failure_never_replaces_legacy(self):
        calls = []
        def rejected():
            calls.append('branch')
            raise ValueError('rejected')
        with self.assertRaises(ValueError):
            self.api['publish_transaction'](lambda: calls.append('release'), lambda: calls.append('payload'),
                rejected, lambda: calls.append('legacy'), lambda: calls.append('check'))
        self.assertEqual(calls, ['release', 'payload', 'branch'])

    def test_publish_order(self):
        calls = []
        self.api['publish_transaction'](*[lambda name=name: calls.append(name)
            for name in ['release', 'payload', 'branch', 'legacy', 'check']])
        self.assertEqual(calls, ['release', 'payload', 'branch', 'check', 'legacy'])

    def test_real_git_branch_preserves_live_feed_and_rejects_races(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            def git(*args, cwd=root):
                return subprocess.check_output(['git', *args], cwd=cwd, stderr=subprocess.DEVNULL).decode().strip()
            git('init', '--bare', 'remote.git')
            git('init', 'work')
            work = root / 'work'
            git('remote', 'add', 'origin', str(root / 'remote.git'), cwd=work)
            branch = self.api['FeedBranch'](work)
            self.assertIsNone(branch.read())
            first = branch.advance(b'first signed feed', None)
            self.assertEqual(branch.read(), (first, b'first signed feed'))
            second = branch.advance(b'second signed feed', first)
            self.assertEqual(git('show', first + ':appcast.xml', cwd=work), 'first signed feed')
            self.assertEqual(git('show', second + ':appcast.xml', cwd=work), 'second signed feed')
            self.assertEqual(git('rev-parse', second + '^', cwd=work), first)
            with self.assertRaises(subprocess.CalledProcessError): branch.advance(b'stale feed', first)
            self.assertEqual(branch.read(), (second, b'second signed feed'))
            self.assertEqual(git('ls-tree', '--name-only', second, cwd=work), 'appcast.xml')

    def test_unrelated_branch_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, stderr=subprocess.DEVNULL).decode().strip()
            git('init'); git('config', 'user.name', 'Test'); git('config', 'user.email', 'test@example.invalid')
            (root / 'unrelated.txt').write_text('preserve')
            git('add', '.'); git('commit', '-m', 'unrelated'); git('branch', 'updates')
            git('remote', 'add', 'origin', str(root))
            with self.assertRaises(ValueError): self.api['FeedBranch'](root).read()

    def test_stage_release_dmgs_verifies_checksums_and_stages_clean_names(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for arch, data in (('universal', b'universal-dmg-bytes'), ('arm64', b'arm64-dmg-bytes')):
                dmg = root / f'Arkiv-{arch}-development.dmg'
                dmg.write_bytes(data)
                digest = self.api['sha256_file'](dmg)
                (root / f'Arkiv-{arch}-development.dmg.sha256').write_text(f'{digest}  {dmg.name}\n', encoding='utf-8')
            staged, digests = self.api['stage_release_dmgs'](root)
            self.assertEqual([path.name for path in staged], ['Arkiv-universal.dmg', 'Arkiv-arm64.dmg'])
            self.assertEqual((root / 'Arkiv-universal.dmg').read_bytes(), b'universal-dmg-bytes')
            self.assertEqual((root / 'Arkiv-arm64.dmg').read_bytes(), b'arm64-dmg-bytes')
            notes = self.api['build_release_notes']('36501', 'abcdef1234567890', digests)
            self.assertIn('Arkiv-universal.dmg', notes)
            self.assertIn('Arkiv-arm64.dmg', notes)
            self.assertIn(digests['Arkiv-universal.dmg'], notes)
            self.assertIn('Open Anyway', notes)
            self.assertIn('GPL-3.0-or-later', notes)

    def test_stage_release_dmgs_fallback_and_rejects_partial_or_tampered(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.assertEqual(self.api['stage_release_dmgs'](root), ([], {}))
            notes = self.api['build_release_notes']('36501', 'abcdef1234567890', {'Arkiv-universal.zip': 'a' * 64})
            self.assertIn('Arkiv-universal.zip', notes)
            self.assertNotIn('Arkiv-universal.dmg', notes)
            (root / 'Arkiv-universal-development.dmg').write_bytes(b'only-one')
            with self.assertRaises(ValueError):
                self.api['stage_release_dmgs'](root)
            for arch, data in (('universal', b'ok'), ('arm64', b'ok')):
                dmg = root / f'Arkiv-{arch}-development.dmg'
                dmg.write_bytes(data)
                digest = self.api['sha256_file'](dmg)
                (root / f'Arkiv-{arch}-development.dmg.sha256').write_text(f'{digest}  {dmg.name}\n', encoding='utf-8')
            (root / 'Arkiv-arm64-development.dmg').write_bytes(b'tampered')
            with self.assertRaises(ValueError):
                self.api['stage_release_dmgs'](root)

    # README download links

    def readme(self, build='37101'):
        """The real README, so a restructured page fails here and not after a release."""
        text = (ROOT / 'README.md').read_text(encoding='utf-8')
        return text.replace(f'dev-{self.api["readme_build"](text)}', f'dev-{build}').replace(
            f'checksums (build {self.api["readme_build"](text)})', f'checksums (build {build})')

    def test_readme_updates_every_active_link_and_no_history(self):
        old = self.readme()
        new = self.api['update_readme'](old, '40101')
        base = 'https://github.com/ish4ra/Arkiv/releases'
        for link, count in ((f'{base}/download/dev-40101/Arkiv-universal.dmg"', 2),
                            (f'{base}/download/dev-40101/Arkiv-universal.dmg)', 1),
                            (f'{base}/download/dev-40101/Arkiv-arm64.dmg"', 2),
                            (f'{base}/download/dev-40101/Arkiv-arm64.dmg)', 1),
                            (f'{base}/download/dev-40101/Arkiv-universal.zip)', 1),
                            (f'{base}/tag/dev-40101"', 1), (f'{base}/tag/dev-40101)', 1),
                            ('checksums (build 40101)', 1)):
            self.assertEqual(new.count(link), count, link)
        self.assertNotIn('37101', new)
        for historical in ('Since build 35301 (Public Beta 1)', 'Public Beta 1 (build 35301)',
                           'development builds after 35301', 'development build 30701'):
            self.assertIn(historical, new)
        changed = [(a, b) for a, b in zip(old.split('\n'), new.split('\n')) if a != b]
        self.assertEqual(len(changed), 9)
        self.assertEqual(len(old), len(new))
        for before, after in changed:
            self.assertEqual(before.replace('37101', '40101'), after)

    def test_readme_does_not_touch_the_same_number_elsewhere(self):
        text = self.readme() + '\nThe old build 37101 (dev-37101) fixed a bug.\n'
        self.assertTrue(self.api['update_readme'](text, '40101').endswith(
            '\nThe old build 37101 (dev-37101) fixed a bug.\n'))

    def test_readme_update_is_idempotent_and_never_downgrades(self):
        text = self.readme('40101')
        self.assertEqual(self.api['update_readme'](text, '40101'), text)
        for older in ('40100', '9999'):
            with self.assertRaisesRegex(ValueError, 'downgrade'):
                self.api['update_readme'](text, older)
        for invalid in ('', 'abc', '-1', '4.5', '040102', '４０１０２', '40102\n'):
            with self.assertRaises(ValueError):
                self.api['update_readme'](text, invalid)

    def test_readme_rejects_missing_malformed_or_inconsistent_links(self):
        text = self.readme()
        link = 'https://github.com/ish4ra/Arkiv/releases/download/dev-37101/'
        broken = {
            'missing link': text.replace(link + 'Arkiv-universal.zip', 'https://example.invalid/'),
            'missing hero link': text.replace(link + 'Arkiv-arm64.dmg', '#', 1),
            'renamed asset': text.replace('Arkiv-universal.zip)', 'Arkiv-universal.zip.old)'),
            'non-numeric build': text.replace('dev-37101/Arkiv-arm64.dmg', 'dev-latest/Arkiv-arm64.dmg', 1),
            'mixed builds': text.replace('dev-37101/Arkiv-arm64.dmg', 'dev-37701/Arkiv-arm64.dmg', 1),
            'missing label': text.replace('(build 37101)', ''),
            'unexpected extra link': text + f'\n[x]({link}Arkiv-universal.zip)\n',
            'unknown asset': text + f'\n[x]({link}Other.pkg)\n',
            'empty': '',
        }
        for name, value in broken.items():
            with self.subTest(name):
                self.assertNotEqual(value, text)
                with self.assertRaises(ValueError):
                    self.api['update_readme'](value, '40101')

    def readme_remote(self, folder, text):
        """A real bare remote with main, plus separate publisher and maintainer clones."""
        root = Path(folder)
        def git(*args, cwd=root):
            return subprocess.check_output(['git', *args], cwd=cwd, stderr=subprocess.DEVNULL).decode().strip()
        git('init', '--bare', '--initial-branch=main', 'remote.git')
        git('clone', 'remote.git', 'maintainer')
        maintainer = root / 'maintainer'
        git('checkout', '-B', 'main', cwd=maintainer)
        git('config', 'user.name', 'Maintainer', cwd=maintainer)
        git('config', 'user.email', 'maintainer@example.invalid', cwd=maintainer)
        (maintainer / 'README.md').write_text(text, encoding='utf-8')
        (maintainer / 'script.sh').write_text('#!/bin/sh\n')
        (maintainer / 'script.sh').chmod(0o755)
        git('add', '.', cwd=maintainer)
        git('commit', '-m', 'Initial', cwd=maintainer)
        git('push', 'origin', 'main', cwd=maintainer)
        # Like actions/checkout: shallow, and with a conflicting bot identity configured.
        git('clone', '--depth=1', (root / 'remote.git').as_uri(), 'publisher')
        git('config', 'user.name', 'github-actions[bot]', cwd=root / 'publisher')
        git('config', 'user.email', 'bot@example.invalid', cwd=root / 'publisher')
        return git, root / 'remote.git', maintainer, root / 'publisher'

    def advance(self, git, maintainer, name):
        (maintainer / name).write_text(name)
        git('add', '.', cwd=maintainer)
        git('commit', '-m', name, cwd=maintainer)
        git('push', 'origin', 'main', cwd=maintainer)
        return git('rev-parse', 'HEAD', cwd=maintainer)

    def test_readme_push_is_an_owner_authored_fast_forward(self):
        with tempfile.TemporaryDirectory() as folder:
            git, remote, maintainer, publisher = self.readme_remote(folder, self.readme())
            # Main moved on while the build ran: the update goes on top of it.
            parent = self.advance(git, maintainer, 'concurrent.txt')
            checkout = git('rev-parse', 'HEAD', cwd=publisher)
            branch = self.api['ReadmeBranch'](publisher, wait=lambda: None)
            commit = branch.publish('40101')
            self.assertEqual(git('rev-parse', 'main', cwd=remote), commit)
            self.assertEqual(git('rev-parse', commit + '^@', cwd=remote), parent)
            self.assertEqual(git('log', '-1', '--format=%an <%ae>|%cn <%ce>|%B', commit, cwd=remote),
                'Ishara Lakshan <ishara@tuta.io>|Ishara Lakshan <ishara@tuta.io>|Update README download links to dev-40101')
            self.assertEqual(git('diff', '--name-status', parent, commit, cwd=remote), 'M\tREADME.md')
            self.assertEqual(git('show', commit + ':README.md', cwd=remote),
                             self.api['update_readme'](self.readme(), '40101').strip())
            self.assertTrue(git('ls-tree', commit, 'script.sh', cwd=remote).startswith('100755'))
            self.assertEqual(git('rev-parse', 'HEAD', cwd=publisher), checkout)
            self.assertEqual(git('status', '--porcelain', cwd=publisher), '')
            # Same build again: no empty commit. Older build: refused.
            self.assertIsNone(branch.publish('40101'))
            with self.assertRaisesRegex(ValueError, 'downgrade'):
                branch.publish('40001')
            self.assertEqual(git('rev-parse', 'main', cwd=remote), commit)

    def test_readme_push_race_is_retried_on_the_new_main(self):
        with tempfile.TemporaryDirectory() as folder:
            git, remote, maintainer, publisher = self.readme_remote(folder, self.readme())
            test, raced, waits = self, [], []
            class Racing(self.api['ReadmeBranch']):
                def commit(self, version):
                    commit = super().commit(version)
                    if not raced:  # Another push lands between our fetch and push.
                        raced.append(test.advance(git, maintainer, 'race.txt'))
                    return commit
            commit = Racing(publisher, wait=lambda: waits.append(1)).publish('40101')
            self.assertEqual(waits, [1])
            self.assertEqual(git('rev-parse', 'main', cwd=remote), commit)
            self.assertEqual(git('rev-parse', commit + '^', cwd=remote), raced[0])

    def test_readme_failure_only_warns(self):
        with tempfile.TemporaryDirectory() as folder:
            git, remote, _, publisher = self.readme_remote(folder, self.readme())
            hook = remote / 'hooks/pre-receive'  # Like a branch rule rejecting the push.
            hook.write_text('#!/bin/sh\nexit 1\n')
            hook.chmod(0o755)
            before, waits = git('rev-parse', 'main', cwd=remote), []
            branch = self.api['ReadmeBranch'](publisher, wait=lambda: waits.append(1))
            assets = dict.fromkeys(self.api['README_ASSETS'], 'digest')
            def refresh(version, assets):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    result = self.api['refresh_readme_links'](branch, version, assets)
                return result, output.getvalue()
            for version, available, reason in (('40101', assets, 'push'), ('30001', assets, 'downgrade'),
                                               ('40101', {'Arkiv-universal.zip': 'digest'}, 'Arkiv-arm64.dmg')):
                result, output = refresh(version, available)
                self.assertFalse(result)
                self.assertTrue(output.startswith('::warning::'))
                self.assertEqual(output.count('\n'), 1)
                self.assertIn(reason, output)
            self.assertEqual(waits, [1, 1])
            self.assertEqual(git('rev-parse', 'main', cwd=remote), before)
            hook.unlink()
            self.assertTrue(refresh('40101', assets)[0])
            self.assertTrue(refresh('40101', assets)[0])

    def test_readme_is_updated_only_after_verified_publication(self):
        publisher = (ROOT / 'scripts/publish-update.py').read_text(encoding='utf-8')
        self.assertLess(publisher.index('\npublish_transaction('), publisher.index('\nrefresh_readme_links('))

    def test_readme_commit_cannot_start_a_workflow_loop(self):
        # GITHUB_TOKEN pushes start no workflows; the path filters hold for any other token too.
        workflows = ROOT / '.github/workflows'
        self.assertIn("paths-ignore:\n      - 'README.md'\n", (workflows / 'macos.yml').read_text(encoding='utf-8'))
        for path in workflows.glob('*.yml'):
            text = path.read_text(encoding='utf-8')
            if '\n  push:' in text and path.name != 'macos.yml':
                push = text.split('\n  push:', 1)[1].split('\n  pull_request:', 1)[0]
                self.assertIn('paths:', push, path.name)
                self.assertNotIn('README', push, path.name)
                self.assertNotIn("'**", push, path.name)


if __name__ == '__main__': unittest.main()
