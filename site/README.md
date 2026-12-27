# BeanPilot website

The public product site: a home page, a guide to exporting
statements (`/bills/`) and the privacy policy, in Chinese (`/`)
and English (`/en/`). Plain HTML and CSS, one script for motion, and no
requests to other hosts, so it can be served from any static host and any subpath.

```bash
node site/build.mjs        # writes site/dist (Node 22, no packages to install)
npx serve site/dist        # or open site/dist/index.html
```

- `config.mjs`: the App Store and TestFlight links and the published address.
  Until a link is set, the buttons say "coming soon". Set `url` once the
  address is known: link previews, canonical and language links need it.
- `src/zh.mjs`, `src/en.mjs`: every word on the site. Keep the two in step.
- `src/bills.mjs`: the export guide. Its steps are other apps' menus, so check them
  now and then, and keep its tags in step with what LedgerCore recognizes.
- `src/pages.mjs`, `src/style.css`: the pages and their look.
- `src/motion.js`: the opening, the scenes that scrolling drives (the bean that
  becomes a phone, pieces lifting off the screen, slips flying in, the dark
  edge, the ledger closing into the bean), the typed sentence, and playing clips
  only while on screen. The page reads the same without it, and all of it is off
  under reduced motion. The opening plays once a visit; any touch, key or scroll
  skips it.
- The lifted pieces are HTML drawn over a screenshot. `answer` and `summary` in
  `src/zh.mjs` and `src/en.mjs` hold their text, and `src/pages.mjs` their place
  on the picture, so retake the picture and those together.
- `src/mark.svg`: the logo in the header and the browser tab.
- `fonts/`: Noto Serif SC and Newsreader for headings, cut down to the
  characters in use. After changing a Chinese heading the build may ask for
  `fonts/subset.py` to be run again.
- `assets/`: screenshots of the app on the sample ledgers, never on a real one.
  `*.webp` are 880 px wide stills, `*.mp4` 720 px wide silent H.264 clips at
  30 fps, each with a poster of the same name. `*-analysis` and `*-widgets` are
  crops. A `-dark` picture must match its light twin pixel for
  pixel, because the dark edge sweeps across both.
  `film-*.mp4` are the promo film, landscape and portrait, with a poster each; it
  exists in Chinese only, so the English page has none.
  `share-*.png` are the link preview images (1200 × 630).

The privacy page is built from `docs/privacy-ios.md`, and the bean from the
app's own drawing in `docs/design/ios-balanced/mascot/mascots.js`; edit them
there. The build stops if the policy uses Markdown it can't render.

## Deployment

The site is at <https://beanpilot.borry.org/>. Until the repository
is connected to Cloudflare Workers Builds, publish by hand from an up-to-date
`main`: `cd site && npx wrangler deploy`. Once connected, `main` deploys itself.

`wrangler.jsonc` builds the site and serves `dist` as static files. `worker.mjs`
runs for the film alone: static files there ignore Range requests, and without
them a player can't seek. To connect the
repository, the dashboard needs only:

- Worker name `beanpilot`, the same as in `wrangler.jsonc`
- Root directory `site`, no build command, deploy command `npx wrangler deploy`
- Production branch `main`, with builds for other branches off
- Build watch paths `site/*`, `docs/privacy-ios.md` and
  `docs/design/ios-balanced/mascot/*`, so other work in this repository doesn't
  redeploy the site

`npx wrangler deploy --dry-run` in this folder checks the configuration without
an account.
