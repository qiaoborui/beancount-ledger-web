// render.mjs <out.mp4>            the whole film, 4 Chromes at once
// render.mjs stills <dir> t t t   single frames
import { spawn, execFileSync } from 'node:child_process'; import { mkdtempSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'; import { tmpdir } from 'node:os';
// FILM=v renders the upright 1080x1920 cut
const V = process.env.FILM === 'v', [W, H] = V ? [1080, 1920] : [1920, 1080];
const HALF = !!process.env.DRAFT; // DRAFT=1: half size, 30 fps
const FPS = HALF ? 30 : 60, dir = new URL('.', import.meta.url).pathname;
process.on('unhandledRejection', (e) => { console.error(e); process.exit(1); });
async function chrome() {
  const prof = mkdtempSync(tmpdir() + '/film-');
  const p = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=0', '--user-data-dir=' + prof, `--window-size=${W},${H}`, '--hide-scrollbars', '--force-device-scale-factor=1', '--allow-file-access-from-files', '--force-color-profile=srgb', '--no-first-run', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const ws = await new Promise((r) => { let s = ''; p.stderr.on('data', (d) => { s += d; const m = s.match(/ws:\S+/); if (m) r(m[0]); }); });
  const port = new URL(ws).port; const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((x) => x.type === 'page');
  const s = new WebSocket(page.webSocketDebuggerUrl); await new Promise((r) => { s.onopen = r; }); let id = 0; const w = new Map();
  s.onmessage = (e) => { const m = JSON.parse(e.data); if (m.id) { w.get(m.id)(m); w.delete(m.id); } };
  const send = (method, params = {}) => new Promise((r, j) => { w.set(++id, (m) => (m.error || m.result.exceptionDetails ? j(new Error(JSON.stringify(m).slice(0, 600))) : r(m.result))); s.send(JSON.stringify({ id, method, params })); });
  await send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: HALF && process.argv[2] !== 'stills' ? .5 : 1, mobile: false });
  await send('Page.navigate', { url: 'file://' + dir + (process.env.PAGE || 'film-v5.html') + (V ? '?v' : '') });
  const ev = (x) => send('Runtime.evaluate', { expression: x, awaitPromise: true, returnByValue: true }).then((r) => r.result.value);
  const t0 = Date.now();
  while (!(await ev('window.ready===true').catch(() => false))) { if (Date.now() - t0 > 30000) throw new Error('page not ready'); await new Promise((r) => setTimeout(r, 100)); }
  if (!(await ev('window.full'))) { if (process.argv[2] === 'stills') console.log('draft: full font missing'); else throw new Error('film/fonts/NotoSerifSC.ttf is missing'); }
  return { shot: async (t) => { await ev(`render(${t})`); return Buffer.from((await send('Page.captureScreenshot', { format: 'png', optimizeForSpeed: true })).data, 'base64'); }, dur: () => ev('DUR'),
    close: () => { const gone = new Promise((r) => p.on('exit', r)); p.kill(); return gone.then(() => rmSync(prof, { recursive: true, force: true, maxRetries: 5 })); } };
}
const [a, ...rest] = process.argv.slice(2);
if (a === 'stills') { const [d, ...ts] = rest; mkdirSync(d, { recursive: true }); const c = await chrome(); for (const t of ts) writeFileSync(`${d}/${Number(t).toFixed(3).padStart(6, '0')}.png`, await c.shot(+t)); await c.close(); } else {
  const N = 4, cs = await Promise.all(Array.from({ length: N }, chrome)), total = Math.round((await cs[0].dur()) * FPS), parts = [];
  await Promise.all(cs.map(async (c, i) => {
    const from = Math.floor(total * i / N), to = Math.floor(total * (i + 1) / N), f = `${dir}part${V ? "v" : "h"}${i}.mkv`; parts[i] = f;
    const x = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'image2pipe', '-c:v', 'png', '-r', FPS, '-i', '-', '-c:v', 'ffv1', '-pix_fmt', 'gbrp', f].map(String), { stdio: ['pipe', 'inherit', 'inherit'] });
    for (let n = from; n < to; n++) if (!x.stdin.write(await c.shot(n / FPS))) await new Promise((r) => x.stdin.once('drain', r));
    x.stdin.end(); await new Promise((r) => x.on('exit', r)); await c.close(); }));
  writeFileSync(dir + `parts${V ? 'v' : 'h'}.txt`, parts.map((f) => `file '${f}'`).join('\n'));
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', dir + `parts${V ? 'v' : 'h'}.txt`, '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264', '-preset', 'slow', '-crf', '12', '-r', String(FPS), '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-movflags', '+faststart', a], { stdio: 'inherit' });
  parts.forEach((f) => rmSync(f)); rmSync(dir + `parts${V ? 'v' : 'h'}.txt`); console.log(total, 'frames');
}
process.exit(0);
