#!/usr/bin/env python3
"""Project licence, third-party notices and their packaging stay consistent."""
from pathlib import Path
import hashlib
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
# SHA-256 of the unmodified GNU GPL v3 text published as gpl-3.0.txt.
GPL3_SHA256 = '3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986'
# LICENSE files of the components that are shipped in or linked by Arkiv.app,
# with the name build-app.sh gives them under Contents/Resources.
PACKAGED_LICENCES = {
    'LICENSE': 'LICENSE.txt',
    'THIRD-PARTY-NOTICES.md': 'THIRD-PARTY-NOTICES.txt',
    'Vendor/7zip/License.txt': 'licenses/7zip-License.txt',
    'Vendor/7zip/copying.txt': 'licenses/7zip-LGPL.txt',
    'licenses/zstd-LICENSE.txt': 'licenses/',
    'licenses/libarchive-COPYING.txt': 'licenses/',
    'Sources/CArkiv/vendor/xz/COPYING.0BSD': 'licenses/xz-0BSD.txt',
    'Sources/CArkiv/vendor/bzip2-LICENSE': 'licenses/',
    'design/document-icons/fonts/OFL.txt': 'licenses/Inter-OFL.txt',
    '.build/checkouts/Sparkle/LICENSE': 'Sparkle-LICENSE.txt',
}


def read(path):
    return (ROOT / path).read_text(encoding='utf-8')


class LicensingTests(unittest.TestCase):
    def test_root_licence_is_the_exact_gpl3_text(self):
        data = (ROOT / 'LICENSE').read_bytes()
        self.assertEqual(hashlib.sha256(data).hexdigest(), GPL3_SHA256)
        self.assertIn(b'GNU GENERAL PUBLIC LICENSE\n                       Version 3, 29 June 2007', data)

    def test_component_licence_files_exist(self):
        for source in PACKAGED_LICENCES:
            if source.startswith('.build/'):
                continue  # Resolved by SwiftPM at build time; verify-app.sh checks the copy.
            self.assertGreater((ROOT / source).stat().st_size, 0, source)
        self.assertIn('GNU LESSER GENERAL PUBLIC LICENSE', read('Vendor/7zip/copying.txt'))
        self.assertIn('Version 2.1', read('Vendor/7zip/copying.txt'))
        self.assertIn('SIL OPEN FONT LICENSE Version 1.1', read('design/document-icons/fonts/OFL.txt'))
        self.assertIn('GNU Lesser General Public License', read('Sources/CArkivSeven/LICENSE'))

    def test_notices_cover_every_shipped_component(self):
        notices = read('THIRD-PARTY-NOTICES.md')
        self.assertIn('GPL-3.0-or-later', notices)
        for component, licence in [('7-Zip', 'LGPL-2.1-or-later'), ('Zstandard', 'BSD-3-Clause'),
                                   ('libarchive', 'BSD-2-Clause'), ('XZ Utils', '0BSD'),
                                   ('bzip2', 'bzip2 licence'), ('zlib', 'zlib licence'),
                                   ('Sparkle', 'MIT'), ('Inter Display', 'SIL Open Font License 1.1')]:
            row = next((line for line in notices.splitlines() if line.startswith('| ' + component)), None)
            self.assertIsNotNone(row, component)
            self.assertIn(licence, row, component)
        self.assertIn('no RAR-restricted code is present', notices)
        self.assertIn('No font file is included in Arkiv.app', notices)

    def test_no_unrar_code_is_compiled(self):
        sources = read('Vendor/7zip/sources.txt').splitlines()
        self.assertTrue(sources)
        for line in sources:
            self.assertNotRegex(line, re.compile(r'(?i)(^|/)rar|unrar'), line)
            # BSD-licensed 7-Zip decoders are not compiled; notices assume so.
            self.assertNotRegex(line, re.compile(r'(?i)lzfse|zstddec|xxh64'), line)

    def test_build_packages_and_verifier_checks_every_notice(self):
        build = read('scripts/build-app.sh')
        verify = read('scripts/verify-app.sh')
        for source, destination in PACKAGED_LICENCES.items():
            target = '"$app/Contents/Resources/' + destination
            if destination.endswith('/'):
                target += '"'
            self.assertIn(f'cp {source} {target}', build, source)
            name = destination if not destination.endswith('/') else 'licenses/' + Path(source).name
            leaf = Path(name).name
            self.assertIn(leaf, verify, f'verify-app.sh does not check {name}')
        self.assertIn('cmp -s LICENSE "$app/Contents/Resources/LICENSE.txt"', verify)
        self.assertIn('cmp -s THIRD-PARTY-NOTICES.md "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt"', verify)

    def test_app_surfaces_licence(self):
        info = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
        self.assertIn('GPL-3.0-or-later', info['NSHumanReadableCopyright'])
        legal = read('Sources/ArkivApp/LegalNotices.swift')
        self.assertIn('static let noticesFile = "THIRD-PARTY-NOTICES.txt"', legal)
        self.assertIn('static let licenceFile = "LICENSE.txt"', legal)
        menu = read('Sources/ArkivApp/main.swift')
        self.assertIn('"Licences and Acknowledgements…", action: #selector(showLegalNotices(_:))', menu)
        self.assertIn('"About Arkiv", action: #selector(showAbout(_:))', menu)

    def test_readme_and_docs_state_the_licence(self):
        readme = read('README.md')
        licensing = readme.split('## Licensing', 1)[1]
        self.assertIn('GPL-3.0-or-later', licensing)
        self.assertIn('[`LICENSE`](LICENSE)', licensing)
        self.assertIn('THIRD-PARTY-NOTICES.md', licensing)
        self.assertNotIn('has not selected', readme)
        for path in ['docs/licensing.md', 'docs/third-party-licenses.md', 'Vendor/7zip/README.md']:
            text = read(path)
            self.assertIn('GPL-3.0-or-later', text, path)
            self.assertNotRegex(text, r'(?i)does not choose a (project-wide )?licen[cs]e', path)
        self.assertIn(GPL3_SHA256, read('docs/licensing.md'))


if __name__ == '__main__':
    unittest.main()
