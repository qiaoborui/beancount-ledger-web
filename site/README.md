# BeanPilot website

The public product site: a home page and the privacy policy, in Chinese (`/`)
and English (`/en/`). Plain HTML and CSS, one small script for motion, and no
requests to other hosts, so it can be served from any static host and any subpath.

```bash
node site/build.mjs        # writes site/dist (Node 22, no packages to install)
npx serve site/dist        # or open site/dist/index.html
```

- `config.mjs`: the App Store and TestFlight links and the published address.
  Until a link is set, the buttons say "coming soon". Set `url` once the
  address is known: link previews, canonical and language links need it.
- `src/zh.mjs`, `src/en.mjs`: every word on the site. Keep the two in step.
- `src/pages.mjs`, `src/style.css`: the pages and their look.
- `src/motion.js`: the typed sentence and playing clips only while on screen.
  The page reads the same without it. Motion is off under reduced motion.
- `src/mark.svg`: the logo in the header and the browser tab.
- `fonts/`: Noto Serif SC and Newsreader for headings, cut down to the
  characters in use. After changing a Chinese heading the build may ask for
  `fonts/subset.py` to be run again.
- `assets/`: screenshots of the app on the sample ledgers, never on a real one.
  `*.webp` are 880 px wide stills, `*.mp4` 720 px wide silent H.264 clips at
  30 fps, each with a poster of the same name. `*-analysis` and `*-widgets` are
  crops. There are no English dark-mode shots yet, so only the Chinese page has
  that section.
  `share-*.png` are the link preview images (1200 × 630).

The privacy page is built from `docs/privacy-ios.md`, and the bean from the
app's own drawing in `docs/design/ios-balanced/mascot/mascots.js`; edit them
there. The build stops if the policy uses Markdown it can't render.
