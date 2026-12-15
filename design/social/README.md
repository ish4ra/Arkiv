# Social launch posters (design-time)

Landscape posters for Arkiv Public Beta 1, for X, LinkedIn, Reddit, Bluesky and
Mastodon. **Design-time only:** nothing here is part of Arkiv.app.

| File | Purpose |
| --- | --- |
| `launch.html` | Hero launch poster: identity, tagline, feature pills, download call to action, Seal Dark icon cluster |
| `showcase.html` | Feature showcase: four highlights and the call to action beside a framed screenshot |
| `social.css`, `poster.js` | Shared palette, motifs and components; `poster.js` lays each poster out on a canvas 900 units high and zooms it to the requested size |
| `render-posters.mjs` | Renders every poster at 1600 × 900 and 1200 × 630, at 2×, into `docs/media/social/`, plus the GitHub social preview |

Every image is an unmodified production asset, only placed and scaled: the
Tension Seal icon (`branding/Arkiv-AppIcon-512.png`), the Seal Dark document
icons (`Resources/DocumentIcons/*/icon_256x256.png`) and
`docs/screenshots/05-browser-wide-dark.png`. Type is Inter Display SemiBold and
Bold from `design/document-icons/fonts` (SIL OFL 1.1); colours are the values
in `design/readme/hero.html`.

## Render

From the repository root (Node.js 22; Playwright 1.63.0's Chromium):

```sh
(cd design/social && npm ci && npx playwright install chromium)
node design/social/render-posters.mjs
```

Output: `docs/media/social/arkiv-{launch,showcase}-{1600x900,1200x630}.png`
(3200 × 1800 and 2400 × 1260 pixels). Each file stays under 5 MB, the limit
for X and LinkedIn; `python3 design/readme/check-readme.py` checks this.

It also writes `arkiv-github-social-preview.jpg`: the launch poster at
1280 × 640 (1×, JPEG quality 95, about 110 KB), GitHub's recommended size; the
script fails if it reaches 1 MB, GitHub's limit. Upload it under the
repository's **Settings → General → Social preview → Edit → Upload an image…**.

To preview a poster, open it in a browser with a size, for example
`showcase.html?w=1200&h=630`.

## Swapping the screenshot

The showcase uses a headless CI capture. When a real-Mac capture exists (any
16:10 window capture, ideally 2×), change `SCREENSHOT` in `showcase.html`, or
pass `&shot=<path relative to design/social>` when previewing, and re-render.
