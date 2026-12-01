<div align="center">

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/arkiv-hero.jpg">
  <img src="docs/media/arkiv-hero.gif" width="100%" alt="Arkiv — Archives, reimagined for Mac. The Arkiv app icon beside the Seal Dark document icons for TAR, 7z, ZIP, RAR and Zstandard.">
</picture>

<br>

**Arkiv is a native macOS archive manager with the depth of 7-Zip and WinRAR, designed properly for the Mac.**<br>
Browse an archive like a folder, take only what you need, and create, verify and edit archives — in a small Swift and AppKit app.

[**Download**](#download-and-install) &nbsp;·&nbsp; [**User guide**](docs/user-guide.md) &nbsp;·&nbsp; [**Formats**](#supported-formats) &nbsp;·&nbsp; [**Roadmap**](#roadmap) &nbsp;·&nbsp; [**Report an issue**](https://github.com/ish4ra/Arkiv/issues)

[![macOS CI](https://github.com/ish4ra/Arkiv/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/ish4ra/Arkiv/actions/workflows/macos.yml?query=branch%3Amain)
[![Document icon themes](https://github.com/ish4ra/Arkiv/actions/workflows/document-icon-themes.yml/badge.svg?branch=main)](https://github.com/ish4ra/Arkiv/actions/workflows/document-icon-themes.yml?query=branch%3Amain)

<sub>macOS 13 or later &nbsp;·&nbsp; Apple Silicon and Intel &nbsp;·&nbsp; Development builds &nbsp;·&nbsp; Free software under <a href="LICENSE">GPL-3.0-or-later</a></sub>

</div>

> [!NOTE]
> **Arkiv is in active early development.** Development builds are ad-hoc signed and **not notarized**, and there is no stable release yet. Several workflows still await validation on a real Mac; see the [feature matrix](docs/feature-matrix.md).

## Why Arkiv

<table>
<tr>
<td width="33%" valign="top">

**Native to the core**<br>
Swift and AppKit throughout: a real Mac table, menus, sheets and shortcuts. No Electron, no web views, no Homebrew.

</td>
<td width="33%" valign="top">

**Light by design**<br>
Bundles only what the default experience needs. Optional content downloads on demand. No background services.

</td>
<td width="33%" valign="top">

**Open without unpacking**<br>
Browse, search, Quick Look and open single files from an archive without extracting the rest.

</td>
</tr>
<tr>
<td valign="top">

**Take only what you need**<br>
Extract a selection or everything, with progress and cancellation. Existing files are never overwritten.

</td>
<td valign="top">

**Create and edit**<br>
ZIP, 7z (AES-256, split volumes), TAR and Zstandard. Add, delete, rename and replace inside eligible ZIP and 7z archives.

</td>
<td valign="top">

**Safety first**<br>
Hostile-path defences, private staging, verified transactional edits and bounded resources, covered by regression tests.

</td>
</tr>
<tr>
<td valign="top">

**Finder integration**<br>
An Arkiv submenu to extract, test and compress, with Services as a fallback.

</td>
<td valign="top">

**Signed in-app updates**<br>
Sparkle verifies every update's EdDSA signature and always asks before installing.

</td>
<td valign="top">

**Document icon themes**<br>
The Seal Dark icons are included. Twenty preserved alternative themes are prepared as optional downloads.

</td>
</tr>
</table>

<!--
  Screenshots: genuine real-Mac captures are pending. docs/media/README.md lists
  exactly what to capture (archive browser, Create Archive, search, extraction,
  Archive Info, Finder submenu, Appearance settings) and how to add them here.
-->

## Document icons

Arkiv ships one document-icon family, **Seal Dark**, drawn in the same aubergine, brass and jade as the app icon. It covers every format Arkiv registers with macOS:

<p align="center">
<img src="docs/media/artwork/seal-dark/ZIP-128.png" width="60" alt="ZIP">
<img src="docs/media/artwork/seal-dark/7z-128.png" width="60" alt="7z">
<img src="docs/media/artwork/seal-dark/TAR-128.png" width="60" alt="TAR">
<img src="docs/media/artwork/seal-dark/RAR-128.png" width="60" alt="RAR">
<img src="docs/media/artwork/seal-dark/GZIP-128.png" width="60" alt="GZIP">
<img src="docs/media/artwork/seal-dark/BZIP2-128.png" width="60" alt="BZIP2">
<img src="docs/media/artwork/seal-dark/XZ-128.png" width="60" alt="XZ">
<img src="docs/media/artwork/seal-dark/ZSTD-128.png" width="60" alt="Zstandard">
<img src="docs/media/artwork/seal-dark/TGZ-128.png" width="60" alt="TGZ">
<img src="docs/media/artwork/seal-dark/TBZ2-128.png" width="60" alt="TBZ2">
<img src="docs/media/artwork/seal-dark/TXZ-128.png" width="60" alt="TXZ">
</p>

Every earlier design is preserved as an **optional theme**, downloaded individually from **Settings → Appearance → Document Icon Theme** rather than bundled with the app. A representative selection, shown from the original archived artwork:

<table>
<tr>
<td align="center" width="25%"><img src="docs/media/artwork/seal-dark-restored/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/seal-dark-restored/7z-256.png" width="56" alt=""><img src="docs/media/artwork/seal-dark-restored/TAR-256.png" width="56" alt=""><br><sub><b>Restored Readability</b><br>C · Seal</sub></td>
<td align="center" width="25%"><img src="docs/media/artwork/seal-dark-aubergine/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/seal-dark-aubergine/7z-256.png" width="56" alt=""><img src="docs/media/artwork/seal-dark-aubergine/TAR-256.png" width="56" alt=""><br><sub><b>Original Aubergine</b><br>C · Seal</sub></td>
<td align="center" width="25%"><img src="docs/media/artwork/seal-wine/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/seal-wine/7z-256.png" width="56" alt=""><img src="docs/media/artwork/seal-wine/TAR-256.png" width="56" alt=""><br><sub><b>Seal Wine</b><br>C · Seal</sub></td>
<td align="center" width="25%"><img src="docs/media/artwork/seal-noir/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/seal-noir/7z-256.png" width="56" alt=""><img src="docs/media/artwork/seal-noir/TAR-256.png" width="56" alt=""><br><sub><b>Seal Noir</b><br>C · Seal</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/media/artwork/seal/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/seal/7z-256.png" width="56" alt=""><img src="docs/media/artwork/seal/TAR-256.png" width="56" alt=""><br><sub><b>Seal Original</b><br>C · Seal</sub></td>
<td align="center"><img src="docs/media/artwork/folio/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/folio/7z-256.png" width="56" alt=""><img src="docs/media/artwork/folio/TAR-256.png" width="56" alt=""><br><sub><b>Folio</b><br>A · Folio</sub></td>
<td align="center"><img src="docs/media/artwork/folio-dark/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/folio-dark/7z-256.png" width="56" alt=""><img src="docs/media/artwork/folio-dark/TAR-256.png" width="56" alt=""><br><sub><b>Folio Dark</b><br>A · Folio</sub></td>
<td align="center"><img src="docs/media/artwork/strata/ZIP-256.png" width="56" alt=""><img src="docs/media/artwork/strata/7z-256.png" width="56" alt=""><img src="docs/media/artwork/strata/TAR-256.png" width="56" alt=""><br><sub><b>Strata</b><br>B · Strata</sub></td>
</tr>
</table>

The full set is 20 themes: these eight, the original partial **Classic** icons (ZIP, 7z, TAR and RAR only) and 11 design variations. The [theme inventory](docs/document-icon-theme-inventory.md) lists each one's source and download size (0.54–8.86 MB).

- **Inside Arkiv**, a selected theme changes archive rows, the window's proxy icon and Archive Info immediately.
- **In Finder and Quick Look**, documents keep the bundled Seal Dark icons, shown while Arkiv is the default app for that type. macOS reads them from the signed app; Arkiv never modifies its bundle or changes your default apps.
- Themes are verified against a signed catalogue, stored outside the app, and keep working offline once installed.

> [!IMPORTANT]
> **Theme downloads are not live yet.** The signed catalogue has not been published, and current builds do not yet contain its production key. Until then, Settings reports that theme downloads are not configured in this build, and Seal Dark stays in use. [Details](docs/document-icon-themes.md).

## Supported formats

A format is listed only once automated fixture tests pass. Recognising an extension does not mean every method inside it works.

| Format | Browse & extract | Create | Edit | Encryption | Test | Split volumes |
| :-- | :-- | :-- | :-- | :-- | :-- | :-- |
| <img src="docs/media/artwork/seal-dark/ZIP-32@2x.png" width="20" alt=""> **ZIP** | Store, Deflate | Yes, the default | Yes¹ | AES-256² | Data, CRC, AES | — |
| <img src="docs/media/artwork/seal-dark/7z-32@2x.png" width="20" alt=""> **7z** | LZMA, LZMA2 | LZMA2 | Yes³ | AES-256, names too | Data, CRC | Read, create⁴ |
| <img src="docs/media/artwork/seal-dark/TAR-32@2x.png" width="20" alt=""> **TAR**⁵ | Yes | Yes | — | — | Structure⁶ | — |
| <img src="docs/media/artwork/seal-dark/ZSTD-32@2x.png" width="20" alt=""> **Zstandard**⁵ | One frame | Yes | — | — | Checksum⁷ | — |
| <img src="docs/media/artwork/seal-dark/GZIP-32@2x.png" width="20" alt=""> **GZIP, BZIP2, XZ** | One file | One file | — | — | Full stream | — |
| <img src="docs/media/artwork/seal-dark/RAR-32@2x.png" width="20" alt=""> **RAR4, RAR5** | Verified variants⁸ | Never | Never | — | Full CRC | Planned |

<p><sub>
¹ Add, delete, rename, new folder, replace and update files and folders, in ordinary single-disk ZIP32 without encryption; encrypted, ZIP64 and multipart ZIPs are read-only.<br>
² AES-256 creation with visible filenames; AES-128/192/256 reading (WinZip AE-1/AE-2).<br>
³ Add, delete, rename and replace a file in single-volume, non-solid 7z with supported methods and metadata, including eligible encrypted archives; solid and split 7z are read-only.<br>
⁴ <code>.7z.001</code> sets of 2–128 parts, up to 4 GiB.<br>
⁵ TAR includes <code>.tar.gz</code>/<code>.tgz</code>, <code>.tar.bz2</code>/<code>.tbz2</code> and <code>.tar.xz</code>/<code>.txz</code>; Zstandard covers <code>.zst</code>, <code>.tar.zst</code> and <code>.tzst</code>. Single compressed stream only.<br>
⁶ TAR has no per-entry checksum, so a passing test is reported as a warning; compressed wrappers are checked separately.<br>
⁷ A frame without a checksum produces a warning.<br>
⁸ RAR4 Store/Normal/Best and RAR5 stored/compressed; encrypted, solid and multipart RAR are rejected (<a href="docs/rar-compatibility.md">RAR matrix</a>).
</sub></p>

**Not supported:** RAR creation, encrypted ZIP editing, ZIP64 AES, legacy ZipCrypto, split ZIP, Zstandard dictionaries and multi-frame streams, ZIPX and disk images. Details: [format evidence](docs/archive-formats.md) · [ZIP AES](docs/zip-aes.md) · [7z](docs/sevenzip.md) · [split 7z](docs/multipart.md) · [compressed TAR](docs/compressed-tar.md) · [Zstandard](docs/zstandard.md) · [standalone compression](docs/standalone-compression.md).

## Download and install

<p align="center"><a href="https://github.com/ish4ra/Arkiv/releases/tag/dev-30201"><b>Download Arkiv development build 30201</b></a> &nbsp;·&nbsp; Universal &nbsp;·&nbsp; macOS 13 or later</p>

There is no stable release yet. **Universal** builds run on both Apple Silicon and Intel Macs; **arm64** builds run on Apple Silicon only.

| Option | Best for | Where |
| --- | --- | --- |
| **Signed development release** (Universal) | The quickest first install, on any supported Mac; no GitHub account needed | [Releases](https://github.com/ish4ra/Arkiv/releases): open the newest **Arkiv Development _build_** (currently [`dev-30201`](https://github.com/ish4ra/Arkiv/releases/tag/dev-30201)) and download `Arkiv-universal.zip` |
| **Development DMG** (arm64 or Universal) | A smaller Apple Silicon–only build, or a disk image | [macOS foundation runs on `main`](https://github.com/ish4ra/Arkiv/actions/workflows/macos.yml?query=branch%3Amain+is%3Asuccess) → **Artifacts** (sign in to GitHub): `Arkiv-arm64-development-dmg` or `Arkiv-universal-development-dmg`, each with a SHA-256 checksum |
| **In-app updates** | Staying current after the first install | **Arkiv → Check for Updates…** |

The Releases page also lists other prereleases, such as document icon theme packs. Those are not Arkiv builds: choose a release named **Arkiv Development**.

**First installation**

1. Unzip the download (for an Actions artifact, unzip GitHub's wrapper first, then optionally run `shasum -a 256 -c Arkiv-*-development.dmg.sha256`).
2. Drag **Arkiv.app** to **Applications** and open it from there.
3. These builds are ad-hoc signed, not Developer ID signed, and **not notarized**, so macOS may say it could not verify Arkiv. If you trust this repository, try to open Arkiv once, then choose **System Settings → Privacy & Security → Open Anyway**. Do not disable Gatekeeper globally. See [signing, notarization and Gatekeeper](docs/release.md#signing-notarization-and-gatekeeper).

**Updates:** after that, **Check for Updates…** downloads the newest `Arkiv-universal.zip` and installs it only after Sparkle verifies its EdDSA signature against the key built into Arkiv, and only with your confirmation. This proves an update came from this project; it is not Apple notarization. See [development updates](docs/updates.md).

## Safety and privacy

- **Your archive is never modified** by browsing, testing or extracting. Edits are transactional and verified before they replace the original.
- **Extraction stays inside the folder you choose.** Path traversal, absolute paths, link tricks and unsafe special files are rejected, and output is staged privately before it is published.
- **No silent overwrites.** Extraction, creation and Finder actions never replace or merge existing files.
- **Bounded resources.** Extraction is capped at 100,000 entries and 20 GiB of output.
- **Passwords are never stored**, logged or passed through URLs. Opening an encrypted archive decodes it to a private temporary file that is deleted on normal cleanup; a crash can leave it behind, and deletion is not secure erasure.
- **No account, telemetry or background service.** Arkiv contacts the network only for:
  - **Updates:** Sparkle's update checks (on request, or on a schedule only if you allow it) and update downloads.
  - **Document icon themes:** the signed theme catalogue, requested only while **Settings → Appearance** is shown or when you choose Refresh Catalogue; preview images for the theme you are viewing; and a theme pack, only when you click Download. Installed themes work offline.

These protections have known limits. For example, the Finder extension's handoff does not authenticate its sender, and extended attributes and timestamps are not restored. See [security and known limits](docs/security.md).

## Roadmap

| State | What |
| --- | --- |
| **Published** in development build 30201 | Archive browser, search and Quick Look · extraction · ZIP, 7z, TAR and Zstandard creation · ZIP and 7z editing · split 7z · RAR reading · Finder integration · signed Sparkle updates · Settings · document icon theme manager (inactive until activation) |
| **Awaiting production activation** | Optional document icon theme downloads: the maintainer must provision the theme signing key and publish the first signed catalogue ([launch guide](docs/document-icon-theme-launch.md)) |
| **Awaiting real-Mac validation** | Broader Finder extension acceptance · Finder rendering of the document icons · the Appearance theme pane · app icon at Dock and Finder sizes · ZIP and TAR associations |
| **Next** | 3 · Native Appearance settings and UI customization → 4 · Finder and Quick Look customization feasibility → 5 · RAR multipart reading → 6 · Split ZIP → 7 · Remaining archive-engine work |
| **Planned** | More RAR methods, encrypted ZIP editing, editing more formats, archive comments · checksums, split/combine, benchmark, command-line companion · a Quick Look extension for archives · Developer ID signing and notarization |

The complete queue is in the [roadmap](docs/roadmap.md), the current state of every feature in the [feature matrix](docs/feature-matrix.md), and the full plan in the [specification](ARKIV_SPEC.md).

## Build from source

Requires macOS 13 or later, the Xcode command-line tools with Swift 5.9+, and Python 3 for the fixture tests.

```sh
python3 scripts/build-sevenzip.py
swift test -Xlinker -L"$PWD/.build/sevenzip" -Xlinker -rpath -Xlinker "$PWD/.build/sevenzip"
scripts/test-engine.sh
scripts/build-app.sh
scripts/build-dmg.sh
open build/Arkiv-arm64-development.dmg
```

The app builds for arm64 by default; set `ARKIV_ARCH=universal` for both build scripts to produce a Universal app. On Linux you can build and test the archive engine (`ArkivCore`), but not the AppKit app.

Arkiv is a Swift package: an AppKit app (`ArkivApp`) on a UI-independent engine (`ArkivCore`) that a future command-line tool can reuse. ZIP, TAR and RAR use the system libarchive; 7z uses a pinned build of the official 7-Zip source with the RAR code excluded. Arkiv never shells out to external tools. See [architecture](docs/architecture.md) and [release and build details](docs/release.md).

## Documentation

| | |
| --- | --- |
| **Using Arkiv** | [User guide](docs/user-guide.md) · [Settings](docs/settings.md) · [Finder Sync](docs/finder-sync.md) · [Services fallback](docs/finder-integration.md) · [Updates](docs/updates.md) |
| **Formats** | [Format evidence](docs/archive-formats.md) · [Feature matrix](docs/feature-matrix.md) · [Creation](docs/creation.md) · [ZIP edits](docs/zip-edits.md) · [7z](docs/sevenzip.md) · [RAR](docs/rar-compatibility.md) · [Integrity](docs/integrity.md) |
| **Document icons** | [Document icons](docs/document-icons.md) · [Themes](docs/document-icon-themes.md) · [Theme inventory](docs/document-icon-theme-inventory.md) · [Format icon coverage](docs/format-icon-coverage.md) · [Branding](branding/README.md) |
| **Safety** | [Security and limits](docs/security.md) · [Extraction compatibility](docs/extraction-compatibility.md) |
| **Development** | [Architecture](docs/architecture.md) · [Release and builds](docs/release.md) · [Roadmap](docs/roadmap.md) · [Licensing](docs/licensing.md) · [Specification](ARKIV_SPEC.md) · [README media](docs/media/README.md) |

Found a problem? [Open an issue](https://github.com/ish4ra/Arkiv/issues) with your macOS version, Mac model, Arkiv build (Arkiv → About Arkiv) and the steps to reproduce it. Please never attach archives that contain private data or passwords.

## Licensing

Arkiv is free software, licensed under the **GNU General Public License, version 3 or (at your option) any later version** (`GPL-3.0-or-later`). See [`LICENSE`](LICENSE). Copyright © 2026 Arkiv contributors.

Third-party components keep their own licences, all compatible with GPL-3.0-or-later:

- **7-Zip 26.04:** Arkiv bundles `libArkivSeven.dylib`, built from a pinned subset of the official source under LGPL-2.1-or-later (some files public domain), with no RAR code. Arkiv's bridge to it is also LGPL-2.1-or-later, so the library stays separately replaceable. Source and rebuild instructions are in [`Vendor/7zip`](Vendor/7zip/README.md) and the [7z backend](docs/sevenzip.md) notes.
- **Zstandard 1.5.7:** compiled in, under its BSD-3-Clause option.
- **libarchive, liblzma (XZ), libbz2 and zlib:** Arkiv uses the copies supplied with macOS. Their BSD, 0BSD and bzip2-licence headers are included for building.
- **Sparkle 2.10.0** (MIT): bundled for updates.
- **Inter Display 4.0** (SIL Open Font License 1.1, [`OFL.txt`](design/document-icons/fonts/OFL.txt)) renders document-icon and README-banner lettering at design time; no font is bundled in the app.

The packaged app contains `LICENSE.txt`, `THIRD-PARTY-NOTICES.txt` and every third-party licence text in `Arkiv.app/Contents/Resources`. In Arkiv, choose **Arkiv → Licences and Acknowledgements…** to read them; **About Arkiv** shows the licence summary.

See [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md), the [licensing decision](docs/licensing.md) and the [source and test-fixture provenance](docs/third-party-licenses.md). Contributions are accepted under GPL-3.0-or-later.
