// Optional real-browser test. No host grants or alternate test manifest.
// NODE_PATH may point at a disposable puppeteer-core installation.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { mkdtemp, readdir, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as wait } from 'node:timers/promises';

const puppeteer = createRequire(import.meta.url)('puppeteer-core');
const folder = fileURLToPath(new URL('..', import.meta.url));
const scratch = await mkdtemp(join(tmpdir(), 'note-todo-chrome-'));
let browser;

function fixture(width, height) {
  return `<!doctype html>
    <html style="scroll-snap-type:y proximity!important;scroll-behavior:smooth">
    <style>
      body { margin:0 }
      canvas { display:block }
      aside { position:fixed;left:0;top:0;width:48px;height:20px;background:#ff0000 }
      footer { position:fixed;right:0;bottom:0;width:48px;height:20px;background:#0000ff }
      section { position:sticky;top:0;height:20px;margin-bottom:-20px;width:90px;background:#00ff00 }
    </style>
    <body style="overflow-anchor:auto;scroll-behavior:smooth!important">
    <section></section><aside style="opacity:1!important"></aside><footer></footer>
    <canvas width="${width}" height="${height}"></canvas>
    <script>
      const ctx = document.querySelector('canvas').getContext('2d');
      for (let y=0; y<${height}; y++) {
        ctx.fillStyle='rgb('+ (y%251) +',100,80)';
        ctx.fillRect(0,y,${width},1);
      }
      ctx.fillStyle='#7131ba';ctx.fillRect(${width}-5,0,5,${height});
    </script></body></html>`;
}

async function source(markup, dpr = 1, height = 460) {
  const page = await browser.newPage();
  await page.setViewport({ width: 640, height, deviceScaleFactor: dpr });
  // Fulfil requests with generated content. Never contact the test origin.
  await page.setRequestInterception(true);
  page.on('request', request => request.respond({ contentType: 'text/html', body: markup }));
  await page.goto('https://fixture.invalid/test', { waitUntil: 'load' });
  await page.evaluate(() => window.scrollTo({ left: 90, top: 315, behavior: 'instant' }));
  await page.bringToFront();
  return page;
}

async function state(page) {
  return page.evaluate(() => ({
    x: scrollX, y: scrollY,
    styles: [...document.querySelectorAll('html,body,section,aside,footer')].map(n => n.getAttribute('style')),
  }));
}

async function shot(ext, page) {
  await ext.triggerAction(page);
  try {
    const target = await browser.waitForTarget(t => t.url().startsWith('chrome-extension://' + ext.id + '/preview.html'),
      { timeout: 15000 });
    const preview = await target.page();
    await preview.waitForFunction(() => document.querySelector('img')?.naturalWidth > 0, { timeout: 14000 });
    return preview;
  } catch (err) {
    const [worker] = await ext.workers();
    if (worker) console.error(await worker.evaluate(async () => {
      const tabs = await chrome.tabs.query({});
      return Promise.all(tabs.map(tab => chrome.action.getTitle({ tabId: tab.id })));
    }));
    for (const tab of await ext.pages()) console.error(await tab.evaluate(() => document.body.innerText));
    throw err;
  }
}

async function verifyCapture(ext) {
  const page = await source(fixture(919, 1379));
  const before = await state(page);
  assert.ok(before.x > 0 && before.y > 0);
  const preview = await shot(ext, page);
  assert.deepEqual(await state(page), before, 'restore original horizontal/vertical scroll and all inline styles');
  const sample = await preview.evaluate(() => {
    const img = document.querySelector('img');
    const canvas = document.createElement('canvas');
    canvas.width = img.naturalWidth;
    canvas.height = img.naturalHeight;
    const c = canvas.getContext('2d');
    c.drawImage(img, 0, 0);
    const pixel = (x, y) => [...c.getImageData(x, y, 1, 1).data].slice(0, 3);
    const bad = [];
    for (let y = 0; y < canvas.height; y++) {
      if (pixel(200, y)[0] !== y % 251) bad.push(y);
    }
    return {
      size: [canvas.width, canvas.height], bad: bad.slice(0, 10),
      header: pixel(5, 5), sticky: pixel(60, 8), footer: pixel(910, 1372),
      right: pixel(917, 490), noHeader: pixel(5, 465), noFooter: pixel(910, 435),
    };
  });
  assert.deepEqual(sample, {
    size: [919, 1379], bad: [], header: [255,0,0], sticky: [0,255,0], footer: [0,0,255],
    right: [113,49,186], noHeader: [465%251,100,80], noFooter: [435%251,100,80],
  });
  // Exercise actual UI download into the temporary directory.
  await preview.click('#download');
  let file;
  for (let i = 0; i < 50 && !file; i++) {
    await wait(100);
    file = (await readdir(scratch)).find(name => name.endsWith('.png'));
  }
  assert.ok(file);
  const bytes = await readFile(join(scratch, file));
  assert.equal(bytes.toString('ascii', 1, 4), 'PNG');
  assert.equal(bytes.readUInt32BE(16), 919);
  assert.equal(bytes.readUInt32BE(20), 1379);
  // Check the actual ClipboardItem without modifying the user's clipboard.
  await preview.evaluate(() => {
    window.copies = [];
    navigator.clipboard.write = async ([item]) => {
      window.copies.push((await item.getType('image/png')).size);
    };
  });
  await preview.click('#copy');
  await preview.waitForFunction(() => window.copies.length === 1);
  assert.deepEqual(await preview.evaluate(() => window.copies), [bytes.length]);
  await preview.click('#zoom');
  assert.equal(await preview.$eval('#zoom', n => n.getAttribute('aria-pressed')), 'true');
  await preview.reload();
  await preview.waitForFunction(() => document.querySelector('#loading').textContent.includes('失效'));
  await preview.close();
  await page.close();
  console.log('PASS two-axis stitch, every scanline, fixed/sticky, restore, download, copy stub, zoom and expiry');
}

try {
  browser = await puppeteer.launch({
    executablePath: process.env.CHROME_PATH, headless: true, pipe: true, enableExtensions: true,
    userDataDir: join(scratch, 'profile'),
    args: ['--no-first-run', '--disable-background-networking', '--disable-sync'],
    ignoreDefaultArgs: ['--hide-scrollbars'],
  });
  console.log(await browser.version());
  await browser.defaultBrowserContext().setDownloadBehavior({ policy: 'allow', downloadPath: scratch });
  const ext = await browser.installExtension(folder);
  const target = await browser.waitForTarget(t => t.type() === 'service_worker' && t.url().includes(ext.id));
  const worker = await target.worker();
  assert.ok(await worker.evaluate(() => chrome.action.onClicked.hasListeners()));
  await verifyCapture(ext);
  await verifyDensity(ext);
  await verifyInterruptions(ext, worker);
  await verifySiteChanges(ext);
  await verifyLongPage(ext);
} finally {
  try { await browser?.close(); }
  finally { await rm(scratch, { recursive: true, force: true, maxRetries: 3 }); }
}

async function verifyDensity(ext) {
  for (const dpr of [1.25, 2]) {
    const page = await source(fixture(600, 961), dpr);
    const before = await state(page);
    const preview = await shot(ext, page);
    const size = await preview.$eval('img', img => [img.naturalWidth, img.naturalHeight]);
    const dims = await page.evaluate(() => [document.scrollingElement.scrollWidth, document.scrollingElement.scrollHeight]);
    // Headless display emulation may still produce a 1x compositor frame.
    assert.ok([1, dpr].some(scale => dims.every((v, i) => Math.round(v * scale) === size[i])),
      'unexpected output ' + size + ' at DPR ' + dpr);
    console.log('emulated DPR', dpr, 'CSS', dims, 'PNG', size);
    assert.deepEqual(await state(page), before);
    await preview.close();
    await page.close();
  }
  console.log('PASS fractional and 2x emulation with real compositor dimensions and restoration');
}

async function verifyInterruptions(ext, worker) {
  for (const kind of ['switch', 'hash', 'reload', 'cancel', 'escape', 'resize', 'too wide']) {
    const page = await source(fixture(kind === 'too wide' ? 17000 : 720, 1160));
    const before = await state(page);
    await ext.triggerAction(page);
    let other;
    if (kind !== 'too wide') {
      await page.waitForFunction(() => document.body.style.scrollSnapType === 'none');
      if (kind === 'switch') other = await browser.newPage();
      if (kind === 'hash') await page.evaluate(() => { location.hash = 'changed'; });
      if (kind === 'reload') await page.reload();
      if (kind === 'cancel') await ext.triggerAction(page);
      if (kind === 'escape') await page.keyboard.press('Escape');
      if (kind === 'resize') await page.setViewport({ width: 650, height: 460 });
    }
    await wait(850);
    if (other) await other.close();
    await page.bringToFront();
    const after = await state(page);
    assert.deepEqual(after.styles, before.styles, kind + ' styles');
    if (!['reload', 'resize'].includes(kind)) assert.deepEqual(after, before, kind + ' position');
    assert.equal((await ext.pages()).length, 0, kind + ' produced a preview');
    const badge = await worker.evaluate(async () => {
      const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
      return chrome.action.getBadgeText({ tabId: tab.id });
    });
    assert.ok(kind === 'too wide' ? badge === '!' : ['', '!'].includes(badge), kind + ' badge ' + badge);
    await page.close();
  }
  console.log('PASS tab change, hash navigation, reload, second click, Escape, resize and over-limit cleanup');
}

async function verifySiteChanges(ext) {
  const page = await source(fixture(600, 1320));
  const before = await state(page);
  await page.evaluate(() => {
    addEventListener('scroll', () => {
      if (document.body.style.scrollSnapType === 'none') {
        document.body.style.color = 'purple';
        document.querySelector('footer').style.borderRadius = '5px';
      }
    });
  });
  const preview = await shot(ext, page);
  assert.deepEqual(await page.evaluate(() => [
    document.body.style.color, document.body.style.scrollSnapType,
    document.body.style.scrollBehavior, document.body.style.getPropertyPriority('scroll-behavior'),
    document.querySelector('footer').style.cssText,
  ]), ['purple', '', 'smooth', 'important', 'border-radius: 5px;']);
  assert.equal((await state(page)).y, before.y);
  await preview.close();
  await page.close();
  console.log('PASS site-owned changes survive restoration');
}

// Optional macOS / Linux diagnostic. Sum of RSS includes shared pages and
// all browser processes. This is not the extension's private allocation.
function monitorRSS() {
  if (!process.env.MEASURE_RSS) return () => {};
  function sample() {
    const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,rss='], { encoding: 'utf8' })
      .trim().split('\n').map(line => line.trim().split(/\s+/).map(Number));
    const processes = new Set([browser.process().pid]);
    let count;
    do {
      count = processes.size;
      for (const [pid, parent] of rows) if (processes.has(parent)) processes.add(pid);
    } while (count !== processes.size);
    return rows.reduce((sum, [pid, , rss]) => sum + (processes.has(pid) ? rss : 0), 0) / 1024;
  }
  const baseline = sample();
  let peak = baseline;
  const timer = setInterval(() => { peak = Math.max(peak, sample()); }, 200);
  return () => {
    clearInterval(timer);
    const end = sample();
    console.log('Chrome tree RSS MiB (baseline, peak, end)', baseline, Math.max(peak, end), end);
  };
}

async function verifyLongPage(ext) {
  const page = await source(`<!doctype html>
    <style>body{margin:0;height:17000px;background:linear-gradient(red,blue)}</style>
    <body></body>`, 1, 1850);
  const before = await state(page);
  const finish = monitorRSS();
  const preview = await shot(ext, page).finally(finish);
  assert.deepEqual(await state(page), before);
  assert.equal(await preview.$eval('#count', n => n.innerText), '1 / 2');
  assert.equal(await preview.$eval('#warning', n => n.innerText), '');
  const h = await preview.$eval('img', n => n.naturalHeight);
  assert.ok(h <= 16384);
  await preview.click('#next');
  await preview.waitForFunction(h => {
    const img = document.querySelector('img');
    return img.complete && img.naturalHeight === 17000 - h;
  }, {}, h);
  assert.equal(await preview.$eval('#count', n => n.innerText), '2 / 2');
  assert.match(await preview.$eval('#download', n => n.download), /-02\.png$/);
  await preview.close();
  await page.close();
  console.log('PASS segmented 17,000 CSS pixel page and numbered preview navigation');
}
