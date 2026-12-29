# Privacy

Arkiv has **no account, no telemetry, no analytics, no crash reporting and no
background service**. Archives, file names, passwords and settings never leave
your Mac.

Arkiv makes network requests in exactly two situations, both to GitHub, which
hosts this project. Like any HTTPS request, they reveal your IP address and a
standard user agent (app name and version) to GitHub; see
[GitHub's privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).
Nothing else is sent: no identifiers, no system profile, no usage data.

## 1. Updates (Sparkle)

| When | Request |
| --- | --- |
| You choose **Arkiv → Check for Updates…**, or an automatic check is due (see below) | `GET https://raw.githubusercontent.com/ish4ra/Arkiv/updates/appcast.xml` |
| You accept an offered update | `GET https://github.com/ish4ra/Arkiv/releases/download/dev-<build>/Arkiv-universal.zip`, redirected by GitHub to `objects.githubusercontent.com` or `release-assets.githubusercontent.com` |

**Automatic checks are on by default**, at most once every 24 hours, and only
once you use Arkiv itself: opening it, an archive or Settings. A launch made
only for a Finder action or Service never checks. Turn them off with
**Settings → Updates → Check for updates automatically** or **Arkiv →
Automatically Check for Updates**; the choice is kept across updates, and a
choice you made in an earlier build still applies. Earlier builds asked
before turning automatic checks on.

Updates are never downloaded or installed automatically: Arkiv always asks
first, and installs only after Sparkle verifies the update's EdDSA signature against the
key built into Arkiv. Sparkle's optional system profiling is not enabled.

## 2. Document icon themes (optional)

| When | Request |
| --- | --- |
| **Settings → Document Icons** is shown, or you choose Refresh Catalogue | `GET https://raw.githubusercontent.com/ish4ra/Arkiv/document-icon-themes/catalog.json` |
| You view one theme's details | Its preview images, from `https://github.com/ish4ra/Arkiv/releases/download/…` |
| You click **Download** | That one theme pack, from `https://github.com/ish4ra/Arkiv/releases/download/…` |

Theme downloads accept redirects only to `github.com`,
`objects.githubusercontent.com` and `release-assets.githubusercontent.com`.
They use an ephemeral connection with no cookies and no cache. Installed
themes work offline; if you never open the theme pane, Arkiv never contacts
the catalogue.

## Never networked

* Opening, browsing, testing, extracting, creating and editing archives.
* The Finder Sync extension (`ArkivFinderSync.appex`) runs in the App Sandbox
  without network access.
* Finder Services, Quick Look and drag and drop.
* **Settings → General → Support Arkiv.** The GitHub Sponsors, Patreon and
  Ko-fi buttons only hand the link to your default web browser when you click
  one. Arkiv makes no request itself, and nothing is opened automatically. The
  platform badges beside them are drawn by the app; no logo or image is
  fetched.

## What stays on your Mac

| Data | Where |
| --- | --- |
| Settings, window and column preferences, Open Recent | macOS preferences for `xyz.isharalakshan.arkiv` |
| Downloaded themes and the last verified catalogue | `~/Library/Application Support/Arkiv/DocumentIconThemes/` |
| Temporary working files (for example decrypted spools while an encrypted archive is open) | Private temporary folders, deleted on normal cleanup. A crash can leave them behind; this is not secure erasure ([details](docs/security.md)) |

Passwords are never saved, logged or written into URLs or arguments.

To remove everything: quit Arkiv, move `Arkiv.app` to the Trash, then delete
`~/Library/Application Support/Arkiv` and run
`defaults delete xyz.isharalakshan.arkiv`.

## Changes

Any new network request will be listed here and in the release notes of the
build that introduces it. Security reports: see [SECURITY.md](SECURITY.md).
