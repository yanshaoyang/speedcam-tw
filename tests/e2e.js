// 模擬開車：node tests/e2e.js（用假資料，不碰 web/data）
const { chromium, devices } = require('playwright');
const http = require('http'), fs = require('fs'), path = require('path');
const WEB = path.join(__dirname, '..', 'web');
const N = (m) => 25.0 + m / 111195;
// A：前方 2000m，速限 60 同方向；B：1000m 處對向；C：4000m，速限 80，雙向
const cams = [[N(2000), 121.5, 60, 0, '測試路A 1號', '南向北'], [N(1000), 121.5, 50, 180, '測試路B 對向', '北向南'],
  [N(4000), 121.5, 80, -1, '測試路C', '雙向']];
const files = { '/data/cameras.json': JSON.stringify({ changed: '2026-12-16 03:17', source: 'test', cams }),
  '/data/status.json': JSON.stringify({ checked: '2026-12-16 03:17', ok: true, count: 3 }) };
const server = http.createServer((req, res) => {
  const u = req.url.split('?')[0];
  if (files[u]) { res.writeHead(200, { 'Content-Type': 'application/json' }); return res.end(files[u]); }
  const f = path.join(WEB, u === '/' ? 'index.html' : u);
  if (!fs.existsSync(f)) { res.writeHead(404); return res.end(); }
  res.writeHead(200, { 'Content-Type': { '.js': 'text/javascript', '.css': 'text/css', '.html': 'text/html' }[path.extname(f)] || 'application/octet-stream' });
  fs.createReadStream(f).pipe(res);
}).listen(8765);

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ ...devices['iPhone 13'], serviceWorkers: 'block' });
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await page.addInitScript(() => {
    const cbs = [];
    Object.defineProperty(navigator, 'geolocation', { value: { watchPosition: (s) => { cbs.push(s); return 1; }, clearWatch() {}, getCurrentPosition() {} } });
    window.__feed = (lat, lon, mps, hdg, t) => cbs.forEach((cb) => cb({ coords: { latitude: lat, longitude: lon, speed: mps, heading: hdg, accuracy: 8 }, timestamp: t }));
  });
  await page.goto('http://localhost:8765/');
  await page.waitForFunction(() => document.getElementById('dataLine').textContent.includes('3 處'));
  await page.click('#btnStart');
  let m = 0, t = 1e6, shot = false;
  const drive = async (until, kmh) => {
    for (; m < until; m += kmh / 3.6, t += 1000) {
      await page.evaluate(([a, s, tt]) => window.__feed(a, 121.5, s, 0, tt), [N(m), kmh / 3.6, t]);
      if (!shot && m > 1900 - 0 && m < 1950) { await page.screenshot({ path: process.argv[2] || '/tmp/e2e.png' }); shot = true; }
    }
  };
  await drive(1000, 70);
  const log1 = await page.evaluate(() => (window.__alertLog || []).slice());
  const card1 = await page.textContent('#card');
  await drive(2300, 70);   // 超速通過 A
  const log2 = await page.evaluate(() => window.__alertLog.slice());
  await drive(4200, 60);   // 守速通過 C
  const log3 = await page.evaluate(() => window.__alertLog.slice());
  console.log({ log1, card1: card1.replace(/\s+/g, ' ').trim(), log2, log3, errors });
  const ok = log1.length === 0 && JSON.stringify(log2) === '["over","over"]' && JSON.stringify(log3) === '["over","over","notice"]' && !errors.length;
  console.log(ok ? 'E2E OK' : 'E2E FAIL');
  await browser.close(); server.close();
  process.exit(ok ? 0 : 1);
})();
