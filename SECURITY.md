# Security policy

Arkiv opens untrusted archives, so security reports are very welcome.

## Supported builds

Arkiv is in development and has no stable release yet. Only the **newest
published build** (the newest `dev-<build>` or *Arkiv Public Beta* release,
also offered through **Arkiv → Check for Updates…**) receives fixes. Please
update and check that a problem still occurs before reporting it.

| Build | Supported |
| --- | --- |
| Newest published development or beta build | Yes |
| Any older build | No; update first |
| Modified forks (see [TRADEMARKS.md](TRADEMARKS.md)) | No; report to the fork |

## Reporting a vulnerability

**Please do not open a public issue for a security problem.**

Report it privately through GitHub:
[**Security → Report a vulnerability**](https://github.com/ish4ra/Arkiv/security/advisories/new).
This needs a free GitHub account; the report stays visible only to you and the
maintainer until an advisory is published.

Please include:

* the Arkiv build (Arkiv → About Arkiv), macOS version and Mac model;
* what an attacker controls (usually: a crafted archive the victim opens) and
  what they gain;
* the smallest reproduction you can share: ideally a script that generates the
  archive from throw-away data. Never send real private files or passwords.

Arkiv is maintained by one person, so reports are handled on a best-effort
basis. You will get a reply in the advisory thread; a fix ships as a normal
signed update, and the advisory credits you unless you prefer otherwise.

## In scope

Problems in code that ships in `Arkiv.app`, for example:

* extraction writing outside the chosen folder (path traversal, symbolic or
  hard links, case-insensitive name collisions), or overwriting existing files;
* archive bombs or hostile input that bypass the documented size and entry
  budgets, crash Arkiv or hang it without a way to cancel;
* an edit, creation or split publication that can lose or corrupt existing data;
* password, encryption or authentication handling (7z AES, WinZip AES);
* the Sparkle update path accepting an update not signed with Arkiv's key;
* the document icon theme catalogue or packs being accepted without a valid
  signature and digest, or written outside Arkiv's theme folder;
* the Finder Sync extension or Services handing Arkiv something that bypasses
  the checks above.

The protections and their known limits are documented in
[docs/security.md](docs/security.md). A limit that is already documented
there (for example, the Finder extension handoff not authenticating its
sender) is still worth reporting if you can show a concrete impact.

## Out of scope

* Gatekeeper warnings on first launch: Arkiv is ad-hoc signed and not
  notarized, and says so ([release notes](docs/release.md#signing-notarization-and-gatekeeper)).
* Vulnerabilities in macOS itself or in Apple's system libraries
  (`libarchive`, `zlib`, `bzip2`, `liblzma`); please report those to Apple.
  Problems in how Arkiv *uses* them are in scope.
* Upstream 7-Zip, Zstandard or Sparkle bugs that do not affect Arkiv; report
  those upstream. If one does affect Arkiv, report it here too.
* Attacks that require an attacker who can already modify the installed app,
  your user account or your preferences.

## Privacy

What Arkiv sends over the network, and when, is described in
[PRIVACY.md](PRIVACY.md).
