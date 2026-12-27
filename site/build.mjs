// Builds the BeanPilot website into site/dist: `node site/build.mjs`.
// Plain HTML and CSS with one small script for motion: no dependencies, no
// requests to other hosts. See site/README.md.
import { cp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import config from './config.mjs';
import { renderMarkdown } from './src/markdown.mjs';
import { home, policy } from './src/pages.mjs';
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

async function write(path, content) {
  const file = join(dist, path);
  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, content);
}

await rm(dist, { recursive: true, force: true });
await cp(join(site, 'assets'), join(dist, 'assets'), { recursive: true });
await cp(join(site, 'src/style.css'), join(dist, 'assets/style.css'));
await cp(join(site, 'src/motion.js'), join(dist, 'assets/motion.js'));
await write('assets/icon.svg', mascot('idle'));
for (const t of [zh, en]) {
  await write(`${t.path}index.html`, home(t, { config, mascot }));
  await write(`${t.path}privacy/index.html`, policy(t, { config, mascot, updated, body: policySection(t.policy.section) }));
}
console.log(`Built ${dist}`);
