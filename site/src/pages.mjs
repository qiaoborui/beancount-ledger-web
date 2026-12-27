const up = (path) => '../'.repeat(path.split('/').length - 1) || './';

function layout(t, { config, mark }, { title, description, path, main, className, script = '' }) {
  const root = up(path);
  const home = path === t.path ? '' : `${root}${t.path}`;
  const sub = path.slice(t.path.length);
  const meta = config.url ? `
<link rel="canonical" href="${config.url}${path}">
<link rel="alternate" hreflang="${t.lang}" href="${config.url}${path}">
<link rel="alternate" hreflang="${t.lang === 'en' ? 'zh-CN' : 'en'}" href="${config.url}${t.other.path}${sub}">
<meta property="og:url" content="${config.url}${path}">
<meta property="og:image" content="${config.url}assets/share-${t.lang === 'en' ? 'en' : 'zh'}.png">
<meta name="twitter:card" content="summary_large_image">` : '';
  return `<!DOCTYPE html>
<html lang="${t.lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${title}</title>
<meta name="description" content="${description}">
<meta name="theme-color" content="#fafafa">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${description}">
<meta property="og:type" content="website">${meta}
<link rel="icon" href="${root}assets/icon.svg" type="image/svg+xml">
<link rel="preload" href="${root}assets/heading-${t.lang === 'en' ? 'latin' : 'zh'}.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="${root}assets/style.css">
</head>
<body class="${className}">
<a class="skip" href="#main">${t.skip}</a>
<header class="band top">
  <a class="brand" href="${home || './'}">${mark}BeanPilot</a>
  <nav>${t.nav.map(([href, label]) => `<a class="wide" href="${home}${href}">${label}</a>`).join('')}<a href="${root}${t.other.path}${sub}" lang="${t.lang === 'en' ? 'zh-CN' : 'en'}">${t.other.label}</a></nav>
</header>
<main id="main">
${main}
</main>
<footer class="band">
  <p>BeanPilot</p>
  <nav><a href="${root}${t.path}privacy/">${t.footer.privacy}</a><a href="${config.issues}">${t.footer.help}</a><a href="${config.source}">${t.footer.source}</a></nav>
  <p>${t.footer.note}</p>
</footer>
${script}</body>
</html>
`;
}

function download(t, config) {
  if (config.appStore) return `<a class="button" href="${config.appStore}">${t.cta.appStore}</a>`;
  if (config.testFlight) return `<a class="button" href="${config.testFlight}">${t.cta.testFlight}</a>`;
  return `<span class="soon">${t.cta.soon}</span>`;
}

export function home(t, ctx) {
  const { config, mascot } = ctx;
  const root = up(t.path);
  // A shot whose name ends in .mp4 is a silent clip with a .webp poster beside it.
  const image = ([name, alt, height, width = height === 1912 ? 880 : 720], lazy = true) => name.endsWith('.mp4')
    ? `<video src="${root}assets/${name}" poster="${root}assets/${name.replace('.mp4', '.webp')}" aria-label="${alt}" width="720" height="${height}" muted loop playsinline preload="${lazy ? 'none' : 'metadata'}"></video>`
    : `<img src="${root}assets/${name}.webp" alt="${alt}" width="${width}" height="${height}"${lazy ? ' loading="lazy"' : ''}>`;
  const phone = (shot, lazy) => `<div class="phone">${image(shot, lazy)}</div>`;

  const main = `<section class="band hero">
  <h1>${t.hero.title.map((line) => `<span>${line}</span>`).join('')}</h1>
  <p class="lead">${t.hero.lead}</p>
  <p class="actions">${download(t, config)}<a class="quiet" href="#say">${t.hero.more}</a></p>
  <div class="stage n${t.hero.shots.length}">${t.hero.shots.map((shot) => phone(shot, false)).join('')}</div>
</section>

<section class="band say" id="say">
  <h2>${t.demo.title}</h2>
  <p class="lead">${t.demo.lead}</p>
  <fieldset>
    <legend>${t.demo.legend}</legend>
    ${t.demo.items.map(([label], i) => `<input type="radio" name="say" id="say-${i}"${i ? '' : ' checked'}><label for="say-${i}">${label}</label>`).join('')}
    <div class="entries">${t.demo.items.map(([, said, head, postings]) => `<div class="entry">
      <blockquote>${said}</blockquote>
      <div class="wrote"><p class="head">${head.replace(/ (#\S+)$/, ' <b>$1</b>')}</p>${postings.map(([account, amount], n) => `<p class="posting" style="--n:${n}"><span>${account.replace(/:/g, ':<wbr>')}</span><span>${amount.replace('-', '−')}</span></p>`).join('')}
      <p class="sum" style="--n:${postings.length}"><span>${t.demo.sum}</span><span>0.00</span></p></div>
    </div>`).join('\n    ')}</div>
  </fieldset>
  <p class="small">${t.demo.note}</p>
</section>

<section class="band wells">
  <article class="wide" id="pilot">
    <div class="copy">
      <h2>${t.pilot.title}</h2>
      <p>${t.pilot.lead}</p>
      <ul class="asks">${t.pilot.asks.map((ask) => `<li>${ask}</li>`).join('')}</ul>
      <p class="small">${t.pilot.model}</p>
    </div>
    ${phone(t.pilot.shot)}
  </article>
  <article class="wide flip" id="import">
    ${phone(t.imports.shot)}
    <div class="copy">
      <h2>${t.imports.title}</h2>
      <p>${t.imports.lead}</p>
      <ul class="names">${t.imports.names.map((name) => `<li>${name}</li>`).join('')}</ul>
      <p class="small">${t.imports.other}</p>
    </div>
  </article>
  ${t.daily.clips.map(([name, title, text, height]) => `<article class="third"><h3>${title}</h3><p>${text}</p>${phone([name, title, height])}</article>`).join('\n  ')}
  ${t.daily.shots.map(([name, title, text, height]) => `<article class="half"><h3>${title}</h3><p>${text}</p><div class="sheet">${image([name, '', height, 880])}</div></article>`).join('\n  ')}
</section>

<section class="band more">
  <h2>${t.daily.title}</h2>
  <dl>${t.daily.more.map(([term, text]) => `<div><dt>${term}</dt><dd>${text}</dd></div>`).join('')}</dl>
</section>

${t.dark ? `<section class="band dark"><div class="ink">
  <h2>${t.dark.title}</h2>
  <p>${t.dark.lead}</p>
  <div class="stage n3">${t.dark.shots.map((shot) => phone(shot)).join('')}</div>
</div></section>` : ''}

<section class="band privacy" id="privacy"><div class="well">
  <div class="copy">
    <h2>${t.privacy.title}</h2>
    <p>${t.privacy.lead}</p>
    <p>${t.privacy.after} <a href="privacy/">${t.privacy.link}</a></p>
  </div>
  <div>
    <h3>${t.privacy.tableTitle}</h3>
    <dl>${t.privacy.rows.map(([when, what]) => `<div><dt>${when}</dt><dd>${what}</dd></div>`).join('')}</dl>
  </div>
</div></section>

<section class="band faq" id="help">
  <h2>${t.faq.title}</h2>
  <div>${t.faq.items.map(([q, a]) => `<details><summary>${q}</summary><p>${a.replace('{issues}', config.issues)}</p></details>`).join('')}</div>
</section>

<section class="band end">
  <div class="bean">${mascot('success')}</div>
  <h2>${t.end.title}</h2>
  <p class="lead">${t.end.lead}</p>
  <p class="actions">${download(t, config)}</p>
  <p class="small">${t.hero.needs}</p>
</section>`;
  return layout(t, ctx, { title: t.title, description: t.description, path: t.path, main, className: 'home', script: `<script src="${root}assets/motion.js"></script>\n` });
}

export function policy(t, ctx) {
  const main = `<article class="band policy">
<h1>${t.policy.title}</h1>
<p class="small">${t.policy.updated} ${ctx.updated}</p>
${ctx.body}
<p><a href="../">${t.policy.back}</a></p>
</article>`;
  return layout(t, ctx, { title: `${t.policy.title} · BeanPilot`, description: t.privacy.lead, path: `${t.path}privacy/`, main, className: 'plain' });
}
