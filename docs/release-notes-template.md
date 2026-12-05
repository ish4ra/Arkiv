# Beta release notes template

Paste this into the GitHub release body when a development build is renamed
*Arkiv Public Beta N (build B)* ([beta release strategy](public-beta-plan.md#beta-release-strategy)).
Replace every `<…>` placeholder and delete sections that do not apply. Keep
the signing, privacy and licence sections unchanged unless the facts change.

---

```markdown
**Arkiv Public Beta <N>** · build <B> · Universal (Apple Silicon and Intel) · macOS 13 or later

Arkiv is a free, open-source native archive manager for macOS. This is a
**beta**: it is tested on CI and on a real Mac, but please keep backups and
report anything odd.

## What's new
- <Highlight 1>
- <Highlight 2>
- Full list of changes since build <previous>: <compare link>

## Install
1. Download **`Arkiv-universal.zip`** below.
2. Optional but recommended: check it. GitHub shows a SHA-256 digest next to
   the file; compare it with the output of
   `shasum -a 256 ~/Downloads/Arkiv-universal.zip`
   It must be: `<sha256>`
3. Unzip it and move **Arkiv.app** to **Applications**.
4. Open Arkiv once. macOS will say it cannot verify the developer (see
   *Signing* below). If you trust this project, open
   **System Settings → Privacy & Security** and click **Open Anyway** for
   Arkiv. You only need to do this once. **Do not disable Gatekeeper.**

Already using Arkiv? Choose **Arkiv → Check for Updates…** instead.

## Signing
Arkiv is **ad-hoc signed and not notarized by Apple**: the project has no paid
Apple Developer membership. That is why macOS asks for the Open Anyway step.
In-app updates are separately signed with this project's EdDSA key, and
Arkiv installs an update only after verifying that signature and asking you.
This proves an update came from this project; it is not an Apple review.

## Known limitations
- RAR is **read-only** (RAR4/RAR5 single-volume, non-solid, unencrypted).
  <Update when RAR multipart ships.>
- Editing (add, rename, delete) works for eligible unencrypted ZIP and
  single-volume, non-solid 7z archives only.
- <Split ZIP (`.z01`, `.zip.001`) is not supported yet. Delete when shipped.>
- Optional document icon themes change icons inside Arkiv; Finder and
  Get Info keep the bundled Seal Dark icons.
- Development-quality status: no stable release yet.
- Full details: [feature matrix](https://github.com/ish4ra/Arkiv/blob/<commit>/docs/feature-matrix.md)

## Privacy
No account, telemetry or background service. Arkiv contacts GitHub only for
update checks and downloads, and for the optional theme catalogue while its
settings pane is open. [Exactly what and when](https://github.com/ish4ra/Arkiv/blob/<commit>/PRIVACY.md).

## Report a problem
[Open an issue](https://github.com/ish4ra/Arkiv/issues/new/choose) (free
GitHub account needed). Never attach private archives or passwords. Security
problems: please report privately ([SECURITY.md](https://github.com/ish4ra/Arkiv/blob/<commit>/SECURITY.md)).

## Licence and source
Arkiv is **GPL-3.0-or-later**; its bundled 7-Zip library is
LGPL-2.1-or-later and replaceable. This build was made from commit
[`<short-sha>`](https://github.com/ish4ra/Arkiv/commit/<commit>); its complete
source is attached below as *Source code (zip / tar.gz)*.
```

---

## Checklist before publishing

- [ ] The build passed real-Mac acceptance ([checklist](real-mac-acceptance.md)).
- [ ] The release is tagged on the exact commit it was built from, and the
      notes name that commit ([licence obligations](release.md#licence-obligations-for-every-release)).
- [ ] The SHA-256 in the notes matches the digest GitHub shows for
      `Arkiv-universal.zip`.
- [ ] Known limitations match the [feature matrix](feature-matrix.md) at that commit.
- [ ] Any new network request is listed in [PRIVACY.md](../PRIVACY.md).
- [ ] The release stays a **prerelease**, and the README download button
      points to it.
