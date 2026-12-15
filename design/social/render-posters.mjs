// Renders the Arkiv Public Beta 1 social posters to PNG at 2×.
//
//   node design/social/render-posters.mjs [output dir]   (default: docs/media/social)
//
// Design-time only; nothing here is part of the app.
import { chromium } from 'playwright';
import { mkdirSync, statSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.resolve(process.argv[2] ?? path.join(here, '../../docs/media/social'));
mkdirSync(out, { recursive: true });

const POSTERS = ['launch', 'showcase'];
const SIZES = [[1600, 900], [1200, 630]];
const SCALE = 2;
// GitHub's repository social preview: 1280 × 640 recommended, under 1 MB.
// Rendered at 1× as JPEG so it stays well inside the limit.
const GITHUB = { poster: 'launch', w: 1280, h: 640, file: 'arkiv-github-social-preview.jpg', quality: 95, limit: 1_000_000 };

const browser = await chromium.launch({ args: ['--force-color-profile=srgb', '--font-render-hinting=none'] });
async function open(poster, w, h, scale) {
  const page = await browser.newPage({ viewport: { width: w, height: h }, deviceScaleFactor: scale });
  const url = pathToFileURL(path.join(here, `${poster}.html`));
  url.search = `?w=${w}&h=${h}`;
  await page.goto(url.href);
  await page.evaluate(async () => {
    await document.fonts.ready;
    await Promise.all([...document.images].map(i => i.decode()));
  });
  const fonts = await page.evaluate(() => [...document.fonts].map(f => `${f.family} ${f.weight} ${f.status}`));
  if (fonts.some(f => !f.endsWith('loaded'))) throw new Error(`Fonts not loaded: ${fonts}`);
  const broken = await page.evaluate(() => [...document.images].filter(i => !i.naturalWidth).map(i => i.src));
  if (broken.length) throw new Error(`Missing images: ${broken}`);
  return page;
}

for (const poster of POSTERS) {
  for (const [w, h] of SIZES) {
    const page = await open(poster, w, h, SCALE);
    const file = path.join(out, `arkiv-${poster}-${w}x${h}.png`);
    await page.screenshot({ path: file });
    console.log(`${path.relative(process.cwd(), file)}  ${w * SCALE}×${h * SCALE}`);
    await page.close();
  }
}
{
  const { poster, w, h, file, quality, limit } = GITHUB;
  const page = await open(poster, w, h, 1);
  const target = path.join(out, file);
  await page.screenshot({ path: target, type: 'jpeg', quality });
  const bytes = statSync(target).size;
  if (bytes >= limit) throw new Error(`${file} is ${bytes} bytes; GitHub needs under ${limit}`);
  console.log(`${path.relative(process.cwd(), target)}  ${w}×${h}, ${bytes} bytes (GitHub social preview)`);
  await page.close();
}
await browser.close();
