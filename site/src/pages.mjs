import guides from './bills.mjs';

const guide = (t) => guides[t.lang === 'en' ? 'en' : 'zh'];
const up = (path) => '../'.repeat(path.split('/').length - 1) || './';

function layout(t, { config, mark }, { title, description, path, main, className, script = '', intro = '' }) {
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
<body class="${className}">${intro}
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
  <nav><a href="${root}${t.path}bills/">${guide(t).footer}</a><a href="${root}${t.path}privacy/">${t.footer.privacy}</a><a href="${config.issues}">${t.footer.help}</a><a href="${config.source}">${t.footer.source}</a></nav>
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

// Pieces of the app's screen drawn again in HTML, so they stay sharp when they
// lift off the screenshot. --y and --h place them on it, in its own pixels.
const lift = (name, y, h, body) => `<i class="hole" style="--y:${y};--h:${h}"></i><div class="lift ${name}" style="--y:${y};--h:${h}">${body}</div>`;

const answer = ({ top, pair, barsTitle, bars, chartTitle, unit, ticks, days }) => `<div class="lifts" aria-hidden="true">
      ${lift('pair', 522 + top, 118, pair.map(([label, value]) => `<p><span>${label}</span><b>${value}</b></p>`).join(''))}
      ${lift('bars', 656 + top, 414, `<h4>${barsTitle}</h4>${bars.map(([label, value, share, size]) => `<p style="--size:${size}"><span>${label}</span><b>${value}</b><span>${share}</span></p>`).join('')}`)}
      ${lift('chart', 1098 + top, 336, `<h4>${chartTitle}<span>${unit}</span></h4><div class="grid">${ticks.map((tick) => `<span>${tick}</span>`).join('')}</div><div class="days">${days.map(([label, size]) => `<p style="--size:${size}"><span>${label}</span></p>`).join('')}</div>`)}
    </div>`;

const summary = ({ page, choose, summary: { range, total, parts, rows } }) => `<div class="lifts" aria-hidden="true">
      ${lift('total', 282, 172, `<span>${range}</span><b><small>${total[0]}</small>${total[1]}</b><div>${parts.map((part) => `<i style="flex:${part}"></i>`).join('')}</div>`)}
      ${lift('rows', 474, rows.length * 96, rows.map(([label, count, value]) => `<p><i></i><b>${label}</b><span>${count}</span><b>${value}</b></p>`).join(''))}
      <div class="glass"><div class="blank"><p>${page}</p><span>${choose}</span></div></div>
    </div>`;

// Every demo entry, over and over: plain Beancount text filling the screen.
const ledgerWall = (t) => {
  const entries = t.demo.items.map(([, , head, postings]) => [head, ...postings.map(([account, amount]) => `  ${account.padEnd(32)}${amount.padStart(14)}`)].join('\n'));
  return Array.from({ length: 36 }, (_, i) => entries[(i + (i / 12 | 0)) % entries.length]).join('\n\n');
};

export function home(t, ctx) {
  const { config, mascot } = ctx;
  const root = up(t.path);
  // A shot whose name ends in .mp4 is a silent clip with a .webp poster beside it.
  const image = ([name, alt, height, width = height === 1912 ? 880 : 720], lazy = true) => name.endsWith('.mp4')
    ? `<video src="${root}assets/${name}" poster="${root}assets/${name.replace('.mp4', '.webp')}" aria-label="${alt}" width="720" height="${height}" muted loop playsinline preload="${lazy ? 'none' : 'metadata'}"></video>`
    : `<img src="${root}assets/${name}.webp" alt="${alt}" width="${width}" height="${height}"${lazy ? ' loading="lazy"' : ''}>`;
  const phone = (shot, lazy) => `<div class="phone">${image(shot, lazy)}</div>`;

  const nightSide = (dark, suffix) => `<div class="title"><h2>${dark.title}</h2><p class="lead">${dark.lead}</p></div>
      <div class="row">${dark.shots.map(([name, alt]) => phone([name + suffix, suffix ? '' : alt, 1912])).join('')}</div>`;

  const main = `<section class="band hero">
  <h1>${t.hero.title.map((line) => `<span>${line}</span>`).join('')}</h1>
  <p class="lead">${t.hero.lead}</p>
  <p class="actions">${download(t, config)}<a class="quiet" href="${t.film ? '#film' : '#say'}">${t.film?.more ?? t.hero.more}</a></p>
  <div class="stage n${t.hero.shots.length}">${t.hero.shots.map((shot) => phone(shot, false)).join('')}</div>
</section>

${t.film ? `<section class="band film">
  <h2>${t.film.title}</h2>
  <p class="lead">${t.film.lead}</p>
  <div class="frame" id="film">${t.film.clips.map(([shape, name, width, height]) => `<video class="${shape}" src="${root}assets/${name}.mp4" poster="${root}assets/${name}-poster.webp" aria-label="${t.film.label}" width="${width}" height="${height}" controls playsinline preload="none"></video>`).join('')}<button type="button" hidden><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5.2v13.6a.8.8 0 0 0 1.2.7l11-6.8a.8.8 0 0 0 0-1.4l-11-6.8a.8.8 0 0 0-1.2.7z"/></svg>${t.film.play}</button></div>
</section>

` : ''}<section class="band say" id="say">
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

<section class="scene" id="pilot" data-scene="answer">
  <div class="pin">
    <div class="title"><h2>${t.pilot.title}</h2><p class="lead">${t.pilot.lead}</p></div>
    <div class="phone"><div class="screen">${image(t.pilot.shot)}${answer(t.pilot.answer)}</div></div>
    <div class="blob" aria-hidden="true"></div>
  </div>
</section>
<section class="band after">
  <ul class="asks">${t.pilot.asks.map((ask) => `<li>${ask}</li>`).join('')}</ul>
  <p class="small">${t.pilot.model}</p>
</section>

<section class="scene" id="import" data-scene="import">
  <div class="pin">
    <div class="title"><h2>${t.imports.title}</h2><p class="lead">${t.imports.lead}</p></div>
    <div class="phone"><div class="screen">${image(t.imports.shot)}${summary(t.imports)}</div></div>
    <div class="slips" aria-hidden="true">${t.imports.slips.map(([name, amount]) => `<p><b>${name}</b><span>${amount}</span></p>`).join('')}</div>
  </div>
</section>
<section class="band after">
  <ul class="names">${t.imports.names.map((name) => `<li>${name}</li>`).join('')}</ul>
  <p class="small">${t.imports.other}</p>
  <a class="quiet" href="bills/">${guide(t).link}</a>
</section>

<section class="band wells">
  ${t.daily.clips.map(([name, title, text, height]) => `<article class="third"><h3>${title}</h3><p>${text}</p>${phone([name, title, height])}</article>`).join('\n  ')}
  ${t.daily.shots.map(([name, title, text, height]) => `<article class="half"><h3>${title}</h3><p>${text}</p><div class="sheet">${image([name, '', height, 880])}</div></article>`).join('\n  ')}
</section>

<section class="band more">
  <h2>${t.daily.title}</h2>
  <dl>${t.daily.more.map(([term, text]) => `<div><dt>${term}</dt><dd>${text}</dd></div>`).join('')}</dl>
</section>

${t.dark ? `<section class="scene night" data-scene="night">
  <div class="pin">
    <div class="side">${nightSide(t.dark, '')}</div>
    <div class="side dim" aria-hidden="true">${nightSide(t.dark, '-dark')}</div>
  </div>
</section>` : ''}

<section class="scene vault" data-scene="vault" id="privacy">
  <div class="pin">
    <div class="black"><pre aria-hidden="true">${ledgerWall(t)}</pre><div class="title"><h2>${t.privacy.title}</h2><p class="lead">${t.privacy.lead}</p></div></div>
  </div>
</section>
<section class="band privacy"><div class="well">
  <div class="copy">
    <h3>${t.privacy.tableTitle}</h3>
    <p>${t.privacy.after} <a href="privacy/">${t.privacy.link}</a></p>
  </div>
  <div>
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
  return layout(t, ctx, { title: t.title, description: t.description, path: t.path, main, className: 'home', intro: `
<script>try{if(!matchMedia('(prefers-reduced-motion: reduce)').matches){document.documentElement.classList.add('motion');if(!location.hash&&!sessionStorage.seen){sessionStorage.seen=1;document.documentElement.classList.add('intro')}}}catch{}</script>
<div class="opening" aria-hidden="true">${t.intro.map((line) => `<p>${line}</p>`).join('')}</div>`, script: `<script src="${root}assets/motion.js"></script>\n` });
}

export function bills(t, ctx) {
  const g = guide(t);
  const row = ([kind, recognized, path, text]) => `<div class="route">
      <p class="kind">${kind}<span class="tag${recognized ? ' ok' : ''}">${recognized ? g.recognized : g.general}</span></p>
      <div><ol>${path.map((step) => `<li>${step}</li>`).join('')}</ol><p>${text}</p></div>
    </div>`;
  const main = `<section class="band guide">
  <h1>${g.title}</h1>
  <p class="lead">${g.lead}</p>
  <ol class="steps">${g.steps.map(([title, text]) => `<li><h3>${title}</h3><p>${text}</p></li>`).join('')}</ol>
  <nav class="jump">${g.groups.map(({ id, title }) => `<a href="#${id}">${title}</a>`).join('')}<a href="#notes">${g.notesTitle}</a></nav>
  <p class="small">${g.legend}</p>
</section>
${g.groups.map(({ id, title, lead, items }) => `<section class="band sources" id="${id}">
  <h2>${title}</h2>${lead ? `\n  <p class="lead">${lead}</p>` : ''}
  ${items.map(([name, rows]) => `<article><h3>${name}</h3><div>${rows.map(row).join('')}</div></article>`).join('\n  ')}
</section>`).join('\n')}
<section class="band faq" id="notes">
  <h2>${g.notesTitle}</h2>
  <div>${g.notes.map(([q, a]) => `<details><summary>${q}</summary><p>${a}</p></details>`).join('')}</div>
</section>
<section class="band checked"><p class="small">${g.checked.replace('{issues}', ctx.config.issues)}</p></section>`;
  return layout(t, ctx, { title: `${g.title} · BeanPilot`, description: g.lead, path: `${t.path}bills/`, main, className: 'plain' });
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
