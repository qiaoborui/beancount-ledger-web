const up = (path) => '../'.repeat(path.split('/').length - 1) || './';

function layout(t, { config, mascot }, { title, description, path, main, className }) {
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
<meta name="theme-color" content="#f3c98f">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${description}">
<meta property="og:type" content="website">${meta}
<link rel="icon" href="${root}assets/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="${root}assets/style.css">
</head>
<body class="${className}">
<a class="skip" href="#main">${t.skip}</a>
<header class="band top">
  <a class="brand" href="${home || './'}">${mascot('idle')}BeanPilot</a>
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
</body>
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
  const image = ([name, alt, height], lazy = true) =>
    `<img src="${root}assets/${name}.webp" alt="${alt}" width="720" height="${height}"${lazy ? ' loading="lazy"' : ''}>`;
  const phone = (shot, lazy) => `<div class="phone">${image(shot, lazy)}</div>`;

  const main = `<section class="band hero">
  <div class="copy">
    <h1>${t.hero.title.map((line) => `<span>${line}</span>`).join(' ')}</h1>
    <p class="lead">${t.hero.lead}</p>
    <p class="actions">${download(t, config)}<a class="quiet" href="#say">${t.hero.more}</a></p>
    <p class="small">${t.hero.needs}</p>
  </div>
  <div class="stage">${phone(t.hero.shot, false)}<div class="bean">${mascot('idle')}</div></div>
</section>

<section class="band say" id="say">
  <h2>${t.demo.title}</h2>
  <p class="lead">${t.demo.lead}</p>
  <fieldset>
    <legend>${t.demo.legend}</legend>
    ${t.demo.items.map(([label], i) => `<input type="radio" name="say" id="say-${i}"${i ? '' : ' checked'}><label for="say-${i}">${label}</label>`).join('')}
    ${t.demo.items.map(([, said, head, postings]) => `<div class="entry">
      <div class="said"><h3>${t.demo.said}</h3><blockquote>${said}</blockquote></div>
      <div class="wrote"><h3>${t.demo.wrote}</h3><div class="code"><p>${head.replace(/ (#\S+)$/, ' <b>$1</b>')}</p>${postings.map(([account, amount]) => `<p class="posting"><span>${account.replace(/:/g, ':<wbr>')}</span><span>${amount}</span></p>`).join('')}</div>
      <p class="sum"><span>${t.demo.sum}</span><span>0.00</span></p></div>
    </div>`).join('\n    ')}
  </fieldset>
  <p class="small">${t.demo.note}</p>
</section>

<section class="band pilot" id="pilot">
  <div class="stage">${/pilot$/.test(t.pilot.shot[0]) && t.pilot.shot[2] < 1200 ? `<div class="sheet">${image(t.pilot.shot)}</div>` : phone(t.pilot.shot)}</div>
  <div class="copy">
    <h2>${t.pilot.title}</h2>
    <p class="lead">${t.pilot.lead}</p>
    <ul class="asks">${t.pilot.asks.map((ask) => `<li>${ask}</li>`).join('')}</ul>
    <p>${t.pilot.model}</p>
  </div>
</section>

<section class="band import" id="import">
  <div class="copy">
    <h2>${t.imports.title}</h2>
    <p class="lead">${t.imports.lead}</p>
  </div>
  <div class="bean">${mascot('tool')}</div>
  <ul class="names">${t.imports.names.map((name) => `<li>${name}</li>`).join('')}</ul>
  <p>${t.imports.other}</p>
</section>

<section class="band daily">
  <h2>${t.daily.title}</h2>
  <div class="shots n${t.daily.shots.length}">${t.daily.shots.map(([name, title, text, height]) => `<figure>${phone([name, '', height])}<figcaption><h3>${title}</h3>${text}</figcaption></figure>`).join('')}</div>
  <dl>${t.daily.more.map(([term, text]) => `<div><dt>${term}</dt><dd>${text}</dd></div>`).join('')}</dl>
</section>

<section class="band privacy" id="privacy">
  <div class="copy">
    <h2>${t.privacy.title}</h2>
    <p class="lead">${t.privacy.lead}</p>
    <p>${t.privacy.after} <a href="privacy/">${t.privacy.link}</a></p>
  </div>
  <div>
    <h3>${t.privacy.tableTitle}</h3>
    <dl>${t.privacy.rows.map(([when, what]) => `<div><dt>${when}</dt><dd>${what}</dd></div>`).join('')}</dl>
  </div>
</section>

<section class="band faq" id="help">
  <h2>${t.faq.title}</h2>
  <div>${t.faq.items.map(([q, a]) => `<details><summary>${q}</summary><p>${a.replace('{issues}', config.issues)}</p></details>`).join('')}</div>
</section>

<section class="band end">
  <div class="copy"><h2>${t.end.title}</h2><p class="lead">${t.end.lead}</p><p class="actions">${download(t, config)}</p></div>
  <div class="bean">${mascot('success')}</div>
</section>`;
  return layout(t, ctx, { title: t.title, description: t.description, path: t.path, main, className: 'home' });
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
