# Licensing

**Decision (2026-12-01):** Arkiv is licensed under the **GNU General Public
License, version 3 or (at your option) any later version** (SPDX:
`GPL-3.0-or-later`). The exact, unmodified GPL v3 text is in
[`LICENSE`](../LICENSE) (SHA-256
`3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986`, the
published `gpl-3.0.txt`). Copyright © 2026 Arkiv contributors.

Exceptions stated in the tree stay in force: the 7-Zip bridge
(`Sources/CArkivSeven`), `scripts/build-sevenzip.py` and Arkiv's changes to
`Vendor/7zip` remain LGPL-2.1-or-later, and every vendored third-party file
keeps its own licence.

## Compatibility with what Arkiv ships

| Component | Licence | How it is combined | Compatible with GPL-3.0-or-later? |
| --- | --- | --- | --- |
| 7-Zip 26.04 subset + Arkiv bridge | LGPL-2.1-or-later, some public domain | Separate dynamic library (`libArkivSeven.dylib`), loaded by `@rpath` | Yes. LGPL-2.1 permits use by a program under any licence when the library stays replaceable, and its "or later" clause and section 3 also allow GPL v3. The compiled subset has no unRAR-restricted file, and the BSD-licensed LZFSE/Zstandard/xxHash decoders in 7-Zip are not compiled. |
| Zstandard 1.5.7 (with xxHash) | BSD-3-Clause option of BSD/GPLv2 | Statically compiled | Yes. Permissive; notice kept. |
| libarchive | BSD-2-Clause (some BSD-3-Clause) | macOS system library; headers vendored | Yes. Permissive; also a system library under GPL v3 section 1. |
| liblzma (XZ Utils) | 0BSD / public domain | macOS system library; headers vendored | Yes. |
| libbz2, zlib | bzip2 licence, zlib licence | macOS system libraries | Yes. |
| Apple frameworks (AppKit, CryptoKit, FinderSync …) | Apple SDK terms | System libraries | Yes, through the GPL v3 "System Libraries" exclusion from Corresponding Source. |
| Sparkle 2.10.0 | MIT (plus permissive notices for its bundled parts) | Bundled framework | Yes. Permissive; licence shipped unchanged. |
| Inter Display 4.0 | SIL OFL 1.1 | Design-time only; not in the app | Not combined with the program. The font files stay under OFL in `design/document-icons/fonts/`; OFL does not cover artwork made with them. |
| Test-only fixtures and Python packages (pyzipper MIT, PyCryptodome BSD/public domain, libarchive BSD corpus) | Permissive | Not shipped | Yes; recorded in [third-party notices](third-party-licenses.md). |

No component is under a licence that is incompatible with GPL v3
(GPL-2.0-only, the unRAR licence, proprietary SDK redistribution terms, or
similar).

## Why GPL-3.0-or-later

Options considered:

* **GPL-3.0-or-later (chosen).** Arkiv is a free desktop app distributed in
  source and binary form on GitHub with Sparkle updates. Strong copyleft keeps
  every redistributed build, fork or modified version free and with its source,
  which is the main goal for a free alternative to closed archive utilities.
  All bundled and linked components are compatible. GPL v3 adds an explicit
  patent licence, the system-library exclusion that covers macOS frameworks,
  and compatibility with Apache-2.0 code if it is ever needed. "Or later"
  matches the 7-Zip LGPL terms and leaves room for future GPL versions.
* **GPL-2.0-only / -or-later.** Compatible with today's components, but GPL v2
  cannot take Apache-2.0 code and lacks v3's patent and system-library wording.
* **LGPL-2.1-or-later for the whole project.** Would match the bridge, but Arkiv
  is an application, not a library; the weaker copyleft adds no benefit.
* **MPL-2.0.** File-level copyleft; would allow proprietary builds that reuse
  Arkiv's files in a closed app, and would allow bundling non-free code such as
  unRAR. Neither suits the project.
* **MIT / BSD / Apache-2.0.** Simplest, and compatible with all components, but
  permit closed-source redistribution of Arkiv itself.

## What the choice means in practice

* **Binary releases.** Every Arkiv.app contains `Contents/Resources/LICENSE.txt`,
  `THIRD-PARTY-NOTICES.txt`, `Sparkle-LICENSE.txt` and
  `licenses/` (7-Zip License and LGPL, Zstandard, libarchive, XZ 0BSD, bzip2,
  Inter OFL). `scripts/build-app.sh` copies them; `scripts/verify-app.sh` fails
  the build if any is missing or differs from the source tree. In the app,
  **About Arkiv** shows the licence summary and a source link, and
  **Arkiv → Licences and Acknowledgements…** opens the notices.
* **Source offer.** Releases are built from the public repository; the tag or
  commit for each release is the Corresponding Source, including the 7-Zip
  subset and its build script.
* **Sparkle updates and code signing.** Update-signing keys and Apple Developer
  ID credentials are not part of the program and are not Corresponding Source.
  A Mac is a general-purpose computer and users can build, ad-hoc sign and run
  their own copy, so GPL v3's installation-information rule for "User
  Products" is not engaged by Arkiv's distribution. People building their own
  copy can set their own feed and key, or run without updates.
* **Mac App Store.** The App Store's usage rules add restrictions that GPL v3
  does not allow, so GPL-licensed Arkiv is not distributed there. App Store
  distribution would need a separate, explicit licensing decision by all
  copyright holders.
* **Future dependencies.** Each must be GPL-3.0-compatible and listed in
  [`THIRD-PARTY-NOTICES.md`](../THIRD-PARTY-NOTICES.md). unRAR source or
  binaries are never added; RAR support stays on the macOS libarchive decoder.
* **Contributions** are accepted under GPL-3.0-or-later (inbound = outbound).

This page records an engineering compatibility review, not legal advice.
`tests/test_licensing.py` guards the licence file, notices, packaging and
README statements in CI.
