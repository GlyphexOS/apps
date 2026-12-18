// chrome_boxes.mjs URL OUT.jsonl [PNG] [ZOOM] - the reference: every element's
// box as a real Chromium lays it out on a phone the size of the reader's page
// (1072 device px wide at the engine's zoom, Android Chrome's user agent), in
// the same format as the engine's GXWEB_BOXES dump. Needs `chromium` and
// Node >= 22 (built-in WebSocket). Used by webtest.py.
import { spawn } from 'node:child_process';
import { writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [url, out, png, zoomArg] = process.argv.slice(2);
const UA = 'Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36';
const DPR = parseFloat(zoomArg || '2.5'), W = Math.round(1072 / DPR), H = Math.round(1170 / DPR);
const profile = mkdtempSync(join(tmpdir(), 'webtest-'));
const chrome = spawn(process.env.CHROMIUM || 'chromium', ['--headless=new', '--disable-gpu', '--no-first-run', '--hide-scrollbars',
  '--remote-debugging-port=0', `--user-data-dir=${profile}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const wsUrl = await new Promise((res, rej) => {
  let buf = '';
  chrome.stderr.on('data', d => { buf += d; const m = buf.match(/DevTools listening on (ws:\S+)/); if (m) res(m[1]); });
  setTimeout(() => rej(new Error('chromium did not start')), 20000);
});
const port = new URL(wsUrl).port;
const targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
const page = targets.find(t => t.type === 'page');
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise(r => ws.addEventListener('open', r));
let id = 0; const waiting = new Map(); const events = [];
ws.addEventListener('message', e => {
  const m = JSON.parse(e.data);
  if (m.id && waiting.has(m.id)) { waiting.get(m.id)(m); waiting.delete(m.id); } else events.push(m);
});
const send = (method, params = {}) => new Promise(r => { const i = ++id; waiting.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
await send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: DPR, mobile: true });
await send('Emulation.setUserAgentOverride', { userAgent: UA, platform: 'Android' });
await send('Emulation.setTouchEmulationEnabled', { enabled: true });
await send('Page.enable');
await send('Page.navigate', { url });
const t0 = Date.now();
while (!events.some(e => e.method === 'Page.loadEventFired') && Date.now() - t0 < 25000) await new Promise(r => setTimeout(r, 200));
await new Promise(r => setTimeout(r, 4000));                 // scripts settle
const expr = `(() => {
  const out = [];
  const se = document.scrollingElement || document.documentElement;
  out.push({ zoom: ${DPR}, width: ${W * DPR}, height: Math.round(se.scrollHeight * ${DPR}) });
  const walk = n => {
    for (let c = n.firstElementChild; c; c = c.nextElementSibling) {
      const t = c.tagName.toLowerCase();
      const o = { tag: t };
      if (c.id) o.id = c.id;
      const cl = c.getAttribute('class'); if (cl && cl.trim()) o.cls = cl.trim().split(/\\s+/).join(' ');
      const tid = c.getAttribute('data-testid'); if (tid) o.testid = tid;
      const cs = getComputedStyle(c);
      const r = c.getBoundingClientRect();
      if (cs.display !== 'none' && (r.width || r.height)) {
        o.x = Math.round((r.left + scrollX) * ${DPR}); o.y = Math.round((r.top + scrollY) * ${DPR});
        o.w = Math.round(r.width * ${DPR}); o.h = Math.round(r.height * ${DPR});
      }
      o.disp = cs.display; o.fs = parseFloat(cs.fontSize);
      o.vis = c.checkVisibility({ contentVisibilityAuto: true, visibilityProperty: true, opacityProperty: false }) ? 'visible' : 'hidden';
      out.push(o);
      if (t !== 'svg' && t !== 'script' && t !== 'style') walk(c);
    }
  };
  walk(document.body);
  return JSON.stringify(out);
})()`;
const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true });
writeFileSync(out, JSON.parse(r.result.result.value).map(o => JSON.stringify(o)).join('\n') + '\n');
if (png) {
  const s = await send('Page.captureScreenshot', { format: 'png' });
  writeFileSync(png, Buffer.from(s.result.data, 'base64'));
}
ws.close(); chrome.kill(); rmSync(profile, { recursive: true, force: true });
process.exit(0);
