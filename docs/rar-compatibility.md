# RAR4 / RAR5 compatibility — Phase 1

RAR is read-only. Arkiv uses Apple's in-process **system libarchive** RAR/RAR5
readers; it neither bundles nor invokes UnRAR, `rar`, Homebrew, or a 7z command.
The actual libarchive version is available through `LibArchiveEngine.version`.
No RAR encoder or restricted RAR source is included. Existing RAR document
artwork and Viewer/Alternate registrations are unchanged. Direct Finder actions
remain restricted to their existing ZIP/7z/TAR policy; open RAR through Arkiv.

## Backend and licensing evidence

The inspected reference readers are upstream libarchive v3.7.4
`archive_read_support_format_rar.c` and `archive_read_support_format_rar5.c`.
They implement stored and compressed decoding and have BSD 2-clause notices
(Tim Kientzle/Andres Mejia; Grzegorz Antoniak respectively). Apple's system copy
can differ; native CI tests the installed implementation on Apple Silicon and
Intel rather than assuming parity with Linux. Neither RAR encryption nor broad
RAR compatibility follows from merely registering these readers.

7-Zip's optional RAR code and UnRAR carry additional restrictions concerning RAR
encoding. They are not integrated here and are not described as unrestricted
LGPL/public-domain components. RAR creation remains a non-goal.

## Evidence matrix

Fixtures come from the independent libarchive v3.7.4 test corpus, not an Arkiv
encoder. `tests/fixtures/rar/provenance.json` records source paths, tag and SHA256;
`licenses/rar-compatibility-fixtures.txt` preserves the associated test notices.
The prior `rar5-stored.rar` fixture and its license also remain intact.

| Variant | Status / evidence |
| --- | --- |
| RAR4 Store (`m0`) | Verified: text, hierarchy, empty directory, relative symlink |
| RAR4 Normal (`m3`), Best (`m5`) | Verified: LZSS fixture payloads, repeated nested files, 20,131,111-byte multi-block payload, complete CRC checks |
| RAR4 Unicode | Verified: Japanese paths, empty file/folder, text and symlink |
| RAR5 Store (`m0`) | Verified: original upstream `helloworld.txt` fixture |
| RAR5 Best compressed (`m5`) | Verified: independently generated polynomial bytes, four-file archive and selective extraction |
| RAR5 Unicode / links | Verified: Unicode regular file, internal hardlink and relative symlink; shared safe link extraction |
| Other ordinary methods `m1`–`m5` | Limited: admitted by header policy, decoder-dependent; not all levels/filter combinations have independent fixture coverage |
| Solid | Unsupported in this phase, including RAR5 although upstream has solid code; rejected before output |
| Encrypted data or headers | Unsupported; RAR4 independent encrypted fixtures reject, RAR5 crypt header/extra records reject. No password prompt or wrong-password claim |
| Multipart `name.partN.rar` sets | Milestone 5: read-only, see [Multipart RAR](#multipart-rar--milestone-5) below. A volume opened as a single archive (any other name) still yields Missing Volume, with no discovery |
| SFX, legacy pre-RAR4, recovery/service/unknown headers, newer RAR5 codec versions | Unsupported by the narrow admission policy |

The corpus covers compressed files up to 20,131,111 bytes, not production-scale
multi-gigabyte compatibility. Large-file eligibility is bounded by existing
limits; larger real-world samples and additional filter coverage remain follow-up
work. No blanket claim about every WinRAR/RAR variant is made.

## Admission, integrity and metadata

A bounded header-only scan precedes libarchive decoding. It validates header
CRCs, block/data bounds and an exact end-of-archive marker, rejects unsupported
policy flags, and enforces entry/declared output budgets. Older archives without
an end marker are intentionally rejected: libarchive can otherwise accept a
truncated archive as EOF. At most 200,000 header blocks, 64 MiB cumulative header
bytes and 2 MiB per RAR5 header are inspected; the cancellation token is checked
between headers. RAR5 window declarations are limited to 16 MiB. RAR4's decoder
memory is controlled by libarchive's own LZSS/PPMd implementation, not a new
Arkiv allocator ceiling. The existing 20 GiB expanded-data and 100,000 entry
limits and 64 KiB copy buffers remain in force.

**Test Archive reads every payload, not just headers.** Arkiv independently
compares every regular-file payload CRC32 to the validated stored value, since
libarchive's stored RAR4 path can omit that comparison. Extraction performs the
same streaming comparison for selected regular files before publishing staging.
An absent CRC causes a Warning after a complete decode, never a fabricated
checksum success. Decoder CRC errors produce CRC Error; malformed/truncated
structures produce Corrupt; unavailable compression/encryption produces
Unsupported Method. There is no password attempt for unsupported encryption.

Browser metadata uses validated header evidence: packed size, method number,
stored CRC32, Unix mode when the recorded host is Unix, otherwise recorded file
attributes. Modification times come from libarchive's archive-entry API. No hash
is calculated for columns. Directories do not invent packed sizes or file CRCs;
synthetic folders invent nothing. The confirmed single-volume/non-solid/plain
policy populates Archive Info; unknown metadata remains absent.

Files, folders and links use the existing destination-relative, no-follow
extractor. Absolute/parent-relative symlink targets remain link objects; later
writes cannot traverse them. Hardlinks resolve only to safe selected regular
files. No-overwrite, cancellation, source revalidation, private staging and
failure cleanup remain shared with other formats. Open File, Quick Look,
nested-archive ownership and lazy drag-out use those same selective workflows.
RAR modification is never enabled.

## Real-Mac acceptance

On Intel and Apple Silicon:

1. Open the stored/normal/best RAR4 and compressed/multiple RAR5 fixtures. Inspect
   names, sizes, method, stored CRC and attributes; confirm editing is disabled.
2. Test each archive; extract one file, two selected files and all contents.
   Compare the extracted data with the documented upstream fixture expectations.
3. Open/Quick Look a regular file and drag files/folders to Finder. Check Unicode,
   empty directories and symlink/hardlink behavior. No extraction sound for previews.
4. Try damaged payload/header and truncated copies; no successful publication of
   partial output. Cancel a decode. Repeat extraction beside existing files and
   confirm existing data is untouched.
5. Test encrypted, solid and first-volume fixtures: clear unsupported/multipart
   results, no automatic sibling-volume access, and no password persistence.

System decoder updates may change supported methods; expand claims only after
independent fixtures and both native CI jobs pass.

## Multipart RAR — milestone 5

Arkiv reads multipart RAR sets named `name.part1.rar`, `name.part2.rar`, ...
(also `part01`, `part001`, `part0001`, any letter case) read-only. Open the
first or **any later volume** with File → Open Archive, Open Recent or Finder →
Open With → Arkiv; every volume must be in the same accessible folder. Only
Apple's in-process system libarchive RAR/RAR5 readers decode the data. There
is no UnRAR, 7-Zip RAR code, external tool, Homebrew or subprocess.

### Evidence

Fixtures are unmodified volumes from the independent libarchive v3.7.4 test
corpus, renamed only to the `.partN.rar` scheme
(`tests/fixtures/rar-multipart/provenance.json` records each upstream path and
SHA-256; notices in `licenses/rar-compatibility-fixtures.txt`).

| Variant | Fixture | Status |
| --- | --- | --- |
| RAR4 stored, one file split across 3 volumes | `rar4-stored-single.part1–3` | CI-verified (Linux engine tests; macOS 15 arm64 and Intel native CI with system libarchive 3.7.4) |
| RAR4 stored, several files split across 6 volumes | `rar4-stored-multiple.part1–6` | CI-verified |
| RAR4 stored tree: hierarchy, empty folders, symlinks, 10 volumes | `rar4-stored-tree.part01–10` | CI-verified |
| RAR5 compressed (`m5`), one file across 8 volumes | `rar5-compressed.part01–08` | CI-verified |
| RAR4 compressed (LZSS/PPMd), 241,647,978-byte payload plus a tree across 4 volumes | `rar4-compressed.part0001–0004` | CI-verified on macOS only: Apple's system libarchive 3.7.4 decodes it on arm64 and Intel, with all CRCs matching. Linux libarchive 3.7.2 reports a CRC mismatch, so the Linux engine tests accept either outcome there |
| RAR5 solid | `rar5-solid.part01–04` | Rejected as unsupported before any output |
| RAR4 or RAR5 encryption, RAR4 solid | header flags | Rejected as unsupported |
| Legacy `name.rar` + `name.r00`, `.r01`, ... | none | **Unsupported.** There is no independent fixture; RAR4 sets without the new-numbering flag are rejected |
| SFX volumes, renamed volumes, mixed sets | — | Unsupported or rejected as a different set |

"CI-verified" means the engine tests and the Swift tests pass on GitHub's
macOS 15 arm64 and Intel runners (and, where noted, on Linux). No real-Mac
verification has been done for any multipart variant yet; see the acceptance
steps below.

### Discovery and safety

* The name rule is `<stem>.part<1–4 digits>.rar`. Every volume of a set must
  use the same digit width and letter case, and the set has at most
  **128 volumes**. A folder holding the same stem in two widths is ambiguous
  and is rejected.
* Names are not evidence. Every volume's RAR main header must mark it as a
  volume, and the first volume must carry the first-volume flag. RAR4 needs
  the new-numbering flag. Volume numbers recorded in the headers must match
  the names, and every RAR version in the set must agree.
* An ordinary single RAR that happens to be named `x.part1.rar` keeps the
  single-archive path.
* Discovery and pinning reuse split 7z's rules: the containing folder is
  opened component by component with `O_NOFOLLOW` and pinned, and siblings
  are opened relative to that descriptor. The folder scan is bounded at
  100,000 names. Volumes must be regular, readable files with a link count of
  one. Symlinks, hardlinks, duplicate identities and empty volumes are
  rejected. Device, inode, size, mode, link count and times are stamped and
  rechecked around decoding, extraction, Open, Quick Look and drag-out.
* Physical input is limited to **20 GiB**. The existing 20 GiB decoded-data
  and 100,000-entry limits also apply.
* RAR volumes are structured containers. They are **never concatenated**:
  libarchive reads them through per-volume descriptor callbacks (`pread` on
  each pinned descriptor) and switches at volume boundaries.
* Before decoding, a bounded header-only scan of every volume does this:
  * validates header CRCs, data bounds and each volume's end marker;
  * checks that every split file continues in the next volume, with the same
    name, size, method and version;
  * requires the end marker's next-volume flag to match the presence of the
    next volume.

### Diagnostics

| Condition | Result |
| --- | --- |
| First volume absent (a later one opened) | Missing Volume: "Missing first volume: name.part1.rar" |
| Interior gap | Missing Volume naming the exact expected file |
| Final volume absent (the last present one says the set continues) | Missing Volume: "Missing volume: name.part4.rar (the set continues after name.part3.rar)" |
| Volumes present after the final volume | Unsupported (rejected) |
| Truncated or corrupt header, damaged payload | Corrupt or CRC Error; nothing is published |
| A volume replaced, resized or retimed while open | The operation fails safely: "changed while open" |
| Cancellation | Cooperative between headers and in every volume read; private output removed |

Test Archive reports **OK** only when every volume was read, every entry was
decoded, and every regular file's CRC32 was compared independently. The
reference is the CRC recorded in the file's final part. An entry without a
stored CRC gives a **Warning**.

### How it works

Opening decodes the whole set once into a private TAR spool. The spool is
created exclusively (`O_EXCL`, no symlink following, mode 0600) in a new
mode-0700 temporary directory. Each file's CRC32
is checked as it streams, and a mismatch removes the spool. Browse, search,
Archive Info, Test, extraction, Open File, Quick Look and drag-out then use the
existing TAR paths. Before every one of those operations the pinned volume set
is revalidated.

Temporary space is up to the decoded size (at most 20 GiB) plus TAR overhead.
The spool lives as long as the archive window or a retained copy needs it, and
cleanup matches the 7z unlock spools. Archive Info shows:

* the format as "RAR (multipart, N volumes)" or "RAR5 (multipart, N volumes)";
* the total physical size of all volumes;
* multipart = yes;
* method, CRC and attributes per entry from the validated headers.

Editing is always disabled: "Multipart RAR volumes are read-only."

### Document icons

Finder types a file by its last extension, so every `name.partN.rar` stays
`com.rarlab.rar-archive` and Finder shows the RAR icon. Arkiv declares no new
type. Inside Arkiv the preserved, unredrawn **RAR-volume** artwork
(`RAR-volume-future`) is used for first and later volumes alike. The same rule
is shared by the engine and `DocumentIconArtwork.isMultipartRARVolume`, and
tests check that the two agree.

* **Seal Dark** bundles the artwork in `Resources/DocumentIconsInApp`.
* **Every downloadable theme** except the partial Classic reproduction already
  carries it in its published pack. Classic falls back to its RAR icon.
* **Preview packs** (catalogue v1) predate this artwork. The app accepts
  preview packs with or without a RAR-volume preview, so no live republication
  is needed.

Details are in [format and icon coverage](format-icon-coverage.md).

### Real-Mac acceptance (outstanding)

On Apple Silicon and Intel, copy each set from `tests/fixtures/rar-multipart`
into a folder in Downloads, then:

1. Open `part1`, then a later volume. Check the file names, the RAR-volume
   icon in the title bar and Archive Info, the total size, multipart = yes, and
   that editing is disabled.
2. Test each set. Extract everything and a selection, and compare the bytes and
   CRCs with `provenance.json` and `tests/test_rar_multipart.py`. Open or
   Quick Look a file, and drag a file and a folder to Finder.
3. Remove the first, a middle and the final volume in turn, and confirm the
   exact Missing Volume wording. Truncate a volume and corrupt a byte. Replace
   a volume while the set is open: extract, Open and drag must fail safely.
   Cancel a large decode (`rar4-compressed`) and confirm cleanup.
4. Confirm the solid and legacy `.r00` sets are rejected cleanly, and that
   Finder still shows the RAR icon for every volume.

System decoder updates may change what decodes; expand these claims only after
independent fixtures pass on both native CI architectures.
