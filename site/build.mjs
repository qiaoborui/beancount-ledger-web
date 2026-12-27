// Builds the BeanPilot website into site/dist: `node site/build.mjs`.
// Plain HTML and CSS with one small script for motion: no dependencies, no
// requests to other hosts. See site/README.md.
import { cp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import config from './config.mjs';
import { renderMarkdown } from './src/markdown.mjs';
import { bills, home, policy } from './src/pages.mjs';
import en from './src/en.mjs';
import zh from './src/zh.mjs';

const site = dirname(fileURLToPath(import.meta.url));
const repo = dirname(site);
const dist = join(site, 'dist');

// The app's own mascot drawing, so the site can't drift from it.
await import('../docs/design/ios-balanced/mascot/mascots.js');
const mascot = (state) => globalThis.Mascot.svg('bean', { state })
  .replace(/ role="img" aria-label="[^"]*"/, ' aria-hidden="true"')
  .replace(/ width="64" height="64"/, '');

const policySource = await readFile(join(repo, 'docs/privacy-ios.md'), 'utf8');
const updated = policySource.match(/Last updated: (\d{4}-\d{2}-\d{2})/)?.[1];
if (!updated) throw new Error('docs/privacy-ios.md has no "Last updated" date');
function policySection(heading) {
  const section = policySource.split(/^## /m).find((part) => part.startsWith(`${heading}\n`));
  if (!section) throw new Error(`docs/privacy-ios.md has no "${heading}" section`);
  return renderMarkdown(section.slice(heading.length + 1));
}

const mark = (await readFile(join(site, 'src/mark.svg'), 'utf8')).trim();

async function write(path, content) {
  const file = join(dist, path);
  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, content);
}

const pages = {};
for (const t of [zh, en]) {
  pages[`${t.path}index.html`] = home(t, { config, mascot, mark });
  pages[`${t.path}bills/index.html`] = bills(t, { config, mark });
  pages[`${t.path}privacy/index.html`] = policy(t, { config, mark, updated, body: policySection(t.policy.section) });
}

// Headings use a font cut down to their own characters: see site/fonts/subset.py.
const headings = Object.values(pages)
  .flatMap((html) => [...html.matchAll(/<h([12])\b[^>]*>(.*?)<\/h\1>|<div (class="opening")[^>]*>(.*?)<\/div>/gs)].map((match) => (match[2] ?? match[4]).replace(/<[^>]*>/g, '')))
  .join('\n');
if (process.argv.includes('--headings')) {
  console.log(headings);
  process.exit();
}
const glyphs = await readFile(join(site, 'fonts/heading-zh.txt'), 'utf8');
const missing = [...new Set(headings)].filter((c) => c >= '\u2e80' && !glyphs.includes(c));
if (missing.length) throw new Error(`The heading font has no ${missing.join('')}: run site/fonts/subset.py`);

await rm(dist, { recursive: true, force: true });
await cp(join(site, 'assets'), join(dist, 'assets'), { recursive: true });
await cp(join(site, 'src/style.css'), join(dist, 'assets/style.css'));
await cp(join(site, 'src/motion.js'), join(dist, 'assets/motion.js'));
for (const name of ['heading-zh', 'heading-latin']) {
  await cp(join(site, `fonts/${name}.woff2`), join(dist, `assets/${name}.woff2`));
}
// Follows the browser's own light or dark tabs.
await write('assets/icon.svg', mark.replace('fill="currentColor"', '').replace(/(<svg[^>]*>)/, '$1<style>path{fill:#111113}@media(prefers-color-scheme:dark){path{fill:#fff}}</style>'));
for (const [path, html] of Object.entries(pages)) await write(path, html);
console.log(`Built ${dist}`);
