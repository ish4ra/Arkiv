#!/usr/bin/env python3
"""Validate the documented file-Service contract in the distributed app plist."""
import plistlib
import sys
from pathlib import Path

EXPECTED = {
    'open': 'Open in Arkiv',
    'extractHere': 'Extract Here with Arkiv',
    'extractFolder': 'Extract to Folder with Arkiv',
    'extractTo': 'Extract To… with Arkiv',
}
# Services cover exactly the document types Arkiv opens. The list is written out
# so that shrinking both plist lists together cannot pass unnoticed.
FILE_TYPES = {
    'public.zip-archive', 'public.tar-archive', 'org.7-zip.7-zip-archive', 'com.rarlab.rar-archive',
    'org.gnu.gnu-zip-archive', 'public.bzip2-archive', 'org.tukaani.xz-archive', 'org.zstandard.zstd',
    'org.gnu.gnu-zip-tar-archive', 'public.tar-bzip2-archive', 'org.tukaani.tar-xz-archive',
    # Other archivers' identifiers for .zst and .tzst (docs/keka-comparison.md).
    'com.facebook.zstandard-archive', 'com.facebook.zstandard-tar-archive',
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate(info):
    services = info.get('NSServices', [])
    require(len(services) == len(EXPECTED), 'Incorrect Finder service count')
    documents = [uti for d in info.get('CFBundleDocumentTypes', []) for uti in d.get('LSItemContentTypes', [])]
    require(len(documents) == len(set(documents)) and set(documents) == FILE_TYPES,
            'CFBundleDocumentTypes and the Services file types differ')
    require({s.get('NSUserData') for s in services} == set(EXPECTED), 'Incorrect Finder actions')
    for service in services:
        require(service.get('NSMenuItem') == {'default': EXPECTED[service['NSUserData']]},
                'Use direct service titles, not slash-separated submenus')
        require(service.get('NSMessage') == 'performFinderAction', 'Incorrect provider selector')
        require(service.get('NSPortName') == info.get('CFBundleExecutable') == 'Arkiv', 'Incorrect provider port')
        require(sorted(service.get('NSSendFileTypes', [])) == sorted(FILE_TYPES),
                'NSSendFileTypes must advertise every archive document type exactly once')
        require(service.get('NSRequiredContext') == {}, 'Use an empty NSRequiredContext for these file Services')
        require('NSSendTypes' not in service, 'Do not declare pasteboard send types for these file Services')
        require('NSReturnTypes' not in service, 'These actions do not return pasteboard data')


if __name__ == '__main__':
    validate(plistlib.loads(Path(sys.argv[1]).read_bytes()))
    print('Verified four Arkiv file Services with NSSendFileTypes and direct titles.')
