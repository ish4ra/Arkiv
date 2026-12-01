# Arkiv third-party notices

Arkiv is free software: you can redistribute it and/or modify it under the
terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version (SPDX: `GPL-3.0-or-later`). The full licence text is in `LICENSE`
(packaged as `Arkiv.app/Contents/Resources/LICENSE.txt`).

Arkiv is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

Copyright (C) 2026 Arkiv contributors.

Arkiv includes or links to the third-party components below. Each keeps its
own licence; nothing here changes those terms. Every licence listed is
compatible with distributing Arkiv as a whole under GPL-3.0-or-later. In the
packaged app, full licence texts are in `Arkiv.app/Contents/Resources/` and
`Arkiv.app/Contents/Resources/licenses/`.

| Component | Version | How Arkiv uses it | Licence | Full text in Arkiv.app |
| --- | --- | --- | --- | --- |
| 7-Zip (selected source subset) | 26.04 | Bundled as a separate, replaceable dynamic library, `Contents/Frameworks/libArkivSeven.dylib` | LGPL-2.1-or-later; some files public domain | `licenses/7zip-License.txt`, `licenses/7zip-LGPL.txt` |
| Arkiv 7-Zip bridge (`Sources/CArkivSeven`) | — | Compiled into `libArkivSeven.dylib` | LGPL-2.1-or-later | `licenses/7zip-LGPL.txt` |
| Zstandard | 1.5.7 | Statically compiled into the Arkiv executable | BSD-3-Clause (chosen from its BSD/GPLv2 dual licence) | `licenses/zstd-LICENSE.txt` |
| xxHash (inside the Zstandard single file) | as shipped with Zstandard 1.5.7 | Statically compiled, as part of Zstandard | BSD (Zstandard's BSD-3-Clause option) | notice retained in `Sources/CZstd/zstd.c` |
| libarchive | macOS system library; 3.7.4 API headers | Links to the copy supplied with macOS; only its public headers are in the source tree | BSD-2-Clause (some files BSD-3-Clause) | `licenses/libarchive-COPYING.txt` |
| XZ Utils / liblzma | macOS system library; 5.8.1 API headers | Links to the copy supplied with macOS; only its public headers are in the source tree | 0BSD (liblzma; earlier releases public domain) | `licenses/xz-0BSD.txt` |
| bzip2 / libbz2 | macOS system library; 1.0.8 API header | Links to the copy supplied with macOS; only its public header is in the source tree | bzip2 licence (BSD-style) | `licenses/bzip2-LICENSE` |
| zlib | macOS system library | Links to the copy supplied with macOS | zlib licence | supplied by Apple with macOS |
| Sparkle | 2.10.0 | Bundled as `Contents/Frameworks/Sparkle.framework` for software updates | MIT (with the notices for its bundled components) | `Sparkle-LICENSE.txt` |
| Inter Display | 4.0 | Design time only: lettering on document icons and README artwork. **No font file is included in Arkiv.app.** | SIL Open Font License 1.1 | `licenses/Inter-OFL.txt` (provided for transparency) |

## 7-Zip

7-Zip Copyright (C) 1999-2026 Igor Pavlov.

Arkiv builds `libArkivSeven.dylib` from a pinned subset of the official 7-Zip
26.04 source (upstream commit `9128b80e3a471108678e2b3ec3c985861c8d7b0f`). The
compiled files are under the GNU LGPL 2.1 or later, except files that are
marked public domain in their own headers. Upstream's `License.txt` also
describes BSD-3-Clause and BSD-2-Clause files (LZFSE, Zstandard and xxHash
decoders) and RAR code under the "unRAR license restriction". **None of those
files are compiled into Arkiv, and no RAR-restricted code is present.** The
upstream licence file is still shipped unchanged.

The library's exact source list, Arkiv's modifications, and rebuild steps are
in `Vendor/7zip/README.md`, `Vendor/7zip/sources.txt` and `docs/sevenzip.md`.
You can rebuild the library from that source and replace
`Contents/Frameworks/libArkivSeven.dylib` with your own build, as the LGPL
allows. The complete corresponding source is in this repository at the commit
used for each release.

## Zstandard

Copyright (c) Meta Platforms, Inc. and affiliates. All rights reserved.
Licensed under the BSD 3-Clause licence. The embedded xxHash code
(Copyright (c) Yann Collet - Meta Platforms, Inc) is used under the same BSD
licence option; its notice is retained in the source. Provenance and checksums:
`docs/zstandard.md` and `Sources/CZstd/checksums.json`.

## libarchive, XZ Utils (liblzma), bzip2 and zlib

Arkiv calls the copies of these libraries that ship with macOS; it does not
bundle its own binaries of them. Their public API headers are vendored because
current macOS SDKs omit them:

- libarchive 3.7.4 headers (`archive.h`, `archive_entry.h`): Copyright (c)
  2003-2010 Tim Kientzle, (c) 2016 Martin Matuska, BSD-2-Clause.
- XZ Utils 5.8.1 headers: 0BSD (`Sources/CArkiv/vendor/xz/COPYING.0BSD`).
- bzip2 1.0.8 header: Copyright (C) 1996-2019 Julian R Seward, bzip2 licence
  (`Sources/CArkiv/vendor/bzip2-LICENSE`).

Apple supplies the notices for the macOS system copies.

## Sparkle

Copyright (c) 2006-2013 Andy Matuschak, 2009-2013 Elgato Systems GmbH,
2011-2014 Kornel Lesiński, 2015-2017 Mayur Pawashe, 2014 C.W. Betts,
2014 Petroules Corporation and 2014 Big Nerd Ranch.
Licensed under the MIT licence. Sparkle's complete `LICENSE` file, including
the notices for the components it bundles, is copied unchanged from the pinned
Sparkle 2.10.0 checkout into `Contents/Resources/Sparkle-LICENSE.txt` at build
time.

Update-signing keys are not part of Arkiv's source code or of this notice. If
you build Arkiv yourself, you can configure your own update feed and public
key, or run without updates.

## Inter Display

Copyright (c) 2016 The Inter Project Authors (https://github.com/rsms/inter).
Licensed under the SIL Open Font License, Version 1.1. The font files are kept
in `design/document-icons/fonts/` with their licence (`OFL.txt`) and are used
only to render artwork while designing. The OFL does not cover artwork made
with the font, and no font file is distributed inside Arkiv.app.

## Test-only material

Test fixtures and test-only Python packages are not shipped in Arkiv.app.
Their provenance and notices are in `docs/third-party-licenses.md` and the
`licenses/` directory of the repository.
