#!/usr/bin/env node
// Renders docs/_banner-preview/index.html into every social banner size.
//
//   node scripts/render_social_banners.js            # writes docs/assets/social-banners/
//   node scripts/render_social_banners.js /tmp/out   # writes somewhere else to preview
//
// Needs Playwright with Chromium. The source is authored 630px tall; each format picks
// a viewport of the right aspect ratio and a deviceScaleFactor that lands on its pixel size.

const path = require('path');
const fs = require('fs');
const { chromium } = require('playwright');

const ROOT = path.resolve(__dirname, '..');
const SOURCE = path.join(ROOT, 'docs', '_banner-preview', 'index.html');
const OUT = path.resolve(process.argv[2] || path.join(ROOT, 'docs', 'assets', 'social-banners'));

const FORMATS = [
  { file: 'agent-sessions-open-graph.png', width: 1200, height: 630 },
  { file: 'agent-sessions-linkedin.png', width: 1200, height: 627 },
  { file: 'agent-sessions-16x9.png', width: 1600, height: 900 },
  { file: 'agent-sessions-x-native.png', width: 1800, height: 900 },
];

(async () => {
  fs.mkdirSync(OUT, { recursive: true });
  const browser = await chromium.launch();
  for (const f of FORMATS) {
    const scale = f.height >= 800 ? f.height / 630 : 1;
    const context = await browser.newContext({
      viewport: { width: Math.round(f.width / scale), height: Math.round(f.height / scale) },
      deviceScaleFactor: scale,
    });
    const page = await context.newPage();
    await page.goto('file://' + SOURCE);
    await page.evaluate(() => document.fonts.ready);
    const target = path.join(OUT, f.file);
    await page.screenshot({ path: target, clip: { x: 0, y: 0, width: f.width / scale, height: f.height / scale } });
    await context.close();
    console.log(`${f.width}x${f.height}  ${path.relative(ROOT, target)}`);
  }
  await browser.close();
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
