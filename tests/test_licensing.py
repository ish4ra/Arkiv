"""Licensing regressions: licence texts, packaging, in-app legal UX and README."""
import hashlib
import plistlib
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
GPL3_SHA256 = '3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986'
PACKAGED = ('LICENSE.txt', 'NOTICE.txt', 'ThirdPartyNotices.txt', 'Inter-OFL.txt', '7zip-License.txt',
            '7zip-LGPL.txt', 'zstd-LICENSE.txt', 'libarchive-COPYING.txt', 'xz-0BSD.txt',
            'bzip2-LICENSE', 'Sparkle-LICENSE.txt')


def text(path):
    return (ROOT / path).read_text(encoding='utf-8')


class LicensingTests(unittest.TestCase):
    def test_gpl_text_is_exact(self):
        self.assertEqual(hashlib.sha256((ROOT / 'LICENSE').read_bytes()).hexdigest(), GPL3_SHA256)

    def test_licence_files_exist_and_are_not_empty(self):
        for path in ('NOTICE', 'TRADEMARKS.md', 'docs/third-party-licenses.md', 'docs/licensing-assessment.md',
                     'design/document-icons/fonts/OFL.txt', 'Vendor/7zip/copying.txt', 'Vendor/7zip/License.txt',
                     'Sources/CArkivSeven/LICENSE', 'Sources/CArkiv/vendor/bzip2-LICENSE',
                     'Sources/CArkiv/vendor/xz/COPYING.0BSD', 'licenses/zstd-LICENSE.txt',
                     'licenses/libarchive-COPYING.txt'):
            with self.subTest(path=path):
                self.assertGreater((ROOT / path).stat().st_size, 0)

    def test_inter_ofl_has_official_header(self):
        self.assertIn('SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007',
                      text('design/document-icons/fonts/OFL.txt'))

    def test_7zip_build_excludes_rar_sources(self):
        for line in text('Vendor/7zip/sources.txt').splitlines():
            self.assertNotRegex(line.lower(), r'unrar|rar\d*\.c|(^|/)rar', line)

    def test_build_packages_and_verify_checks_every_notice(self):
        build, verify = text('scripts/build-app.sh'), text('scripts/verify-app.sh')
        for name in PACKAGED:
            with self.subTest(name=name):
                self.assertIn(name, build)
                self.assertIn(name, verify)
        self.assertIn('design/document-icons/fonts/OFL.txt', build)

    def test_bundle_copyright_names_the_licence(self):
        info = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
        self.assertIn('GPL-3.0-or-later', info['NSHumanReadableCopyright'])

    def test_legal_ui_is_wired(self):
        legal, main = text('Sources/ArkivApp/LegalNotices.swift'), text('Sources/ArkivApp/main.swift')
        self.assertIn('enum LegalNotices', legal)
        for symbol in ('showAbout(_', 'showLegalNotices(_'):
            self.assertIn(symbol, main)
        self.assertIn('Licences and Acknowledgements…', main)
        self.assertIn('noticesFile = "ThirdPartyNotices.txt"', legal)

    def test_readme_licensing_section(self):
        readme = text('README.md')
        section = readme[readme.index('## Licensing'):]
        self.assertIn('GPL-3.0-or-later', section)
        for target in ('(LICENSE)', '(NOTICE)', '(TRADEMARKS.md)', '(docs/third-party-licenses.md)'):
            self.assertIn(target, section)

    def test_ci_runs_this_suite(self):
        self.assertIn('python3 tests/test_licensing.py -v', text('.github/workflows/macos.yml'))


if __name__ == '__main__':
    unittest.main()
