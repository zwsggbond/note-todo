import { CaptureError, limits, plan, drawTile, bitmapScale } from './plan.mjs';
import { preparePage, pageStep } from './page.mjs';

let running;
let nextShot = 0;
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

async function badge(tabId, text, title) {
  await Promise.allSettled([
    chrome.action.setBadgeText({ tabId, text }),
    chrome.action.setTitle({ tabId, title }),
    chrome.action.setBadgeBackgroundColor({ tabId, color: text === '!' ? '#AF312B' : '#116A56' }),
  ]);
}

function stopOnChange(job) {
  const { id, windowId } = job.tab;
  const stop = () => { job.cancelled = true; };
  const listeners = [
    [chrome.tabs.onActivated, info => {
      if (info.windowId === windowId && info.tabId !== id) stop();
    }],
    [chrome.tabs.onUpdated, (tabId, change) => {
      if (tabId === id && (change.status === 'loading' || change.url)) stop();
    }],
    [chrome.tabs.onRemoved, tabId => { if (tabId === id) stop(); }],
    [chrome.tabs.onDetached, tabId => { if (tabId === id) stop(); }],
    [chrome.tabs.onReplaced, (_, removed) => { if (removed === id) stop(); }],
  ];
  for (const [event, listen] of listeners) event.addListener(listen);
  return () => {
    for (const [event, listen] of listeners) event.removeListener(listen);
  };
}

async function check(job) {
  const tab = await chrome.tabs.get(job.tab.id);
  if (job.cancelled || !tab.active || tab.windowId !== job.tab.windowId
      || tab.url !== job.tab.url || tab.pendingUrl || tab.status !== 'complete') {
    throw new CaptureError('标签页已切换或网页尚未加载完成，已停止截图。');
  }
}

async function inject(job, func, ...args) {
  const target = { tabId: job.tab.id };
  if (job.documentId) target.documentIds = [job.documentId];
  const [frame] = await chrome.scripting.executeScript({ target, func, args: [job.id, ...args] });
  if (!frame?.documentId || frame.frameId !== 0 || !frame.result) {
    throw new CaptureError('无法访问原网页，已停止截图。');
  }
  job.documentId = frame.documentId;
  if (frame.result.error) throw new CaptureError(frame.result.error);
  return frame.result;
}

async function takeTile(job, tile) {
  await check(job);
  await inject(job, pageStep, 'move', tile);
  if (nextShot > performance.now()) await delay(nextShot - performance.now());
  await inject(job, pageStep, 'verify', tile);
  await check(job);
  nextShot = performance.now() + limits.interval;
  const data = await chrome.tabs.captureVisibleTab(job.tab.windowId, { format: 'png' });

  // captureVisibleTab addresses a window, not a tab. Discard a racing frame
  // before decoding it if the original document or active tab has changed.
  await check(job);
  const screen = await inject(job, pageStep, 'verify', tile);
  const bitmap = await createImageBitmap(await (await fetch(data)).blob());
  return { bitmap, screen };
}

async function capture(job) {
  if (!/^https?:\/\//i.test(job.tab.url ?? '')) {
    throw new CaptureError('请在普通 HTTP 或 HTTPS 网页上使用整页截图。');
  }
  await check(job);
  const size = await inject(job, preparePage, job.tab.url);
  let layout = plan(size);
  const images = [];
  let bytes = 0, frame = 0, frameWidth, frameHeight;
  for (let i = 0; i < layout.sheets.length; i++) {
    let sheet = layout.sheets[i];
    let canvas, ctx;
    try {
      for (let j = 0; j < sheet.tiles.length; j++) {
        if (performance.now() - job.start >= limits.duration) {
          if (!images.length) throw new CaptureError('截图超时，请改用桌面滚动截图。');
          return { images, warning: '已到时间上限，只保留了完成的分段。' };
        }
        await badge(job.tab.id, String(++frame), '正在截图 ' + frame + ' / ' + layout.frames + ' · 再次点击取消');
        const { bitmap, screen } = await takeTile(job, sheet.tiles[j]);
        try {
          if (frame === 1) {
            frameWidth = bitmap.width;
            frameHeight = bitmap.height;
            // Tile positions are in CSS pixels. Only the output scale and
            // grouping into sheets can change after seeing the first bitmap.
            layout = plan({ ...size, dpr: bitmapScale(bitmap, size) });
            sheet = layout.sheets[0];
          }
          if (bitmap.width !== frameWidth || bitmap.height !== frameHeight) {
            throw new CaptureError('截图尺寸发生变化，请保持窗口大小和缩放不变。');
          }
          if (!canvas) {
            canvas = new OffscreenCanvas(sheet.width, sheet.height);
            ctx = canvas.getContext('2d', { alpha: false });
            if (!ctx) throw new CaptureError('无法分配画布，请缩小窗口后重试。');
          }
          drawTile(ctx, bitmap, sheet, sheet.tiles[j], screen);
        } finally {
          bitmap.close();
        }
      }
      if (ctx.isContextLost()) throw new CaptureError('画布资源不足，请缩小窗口后重试。');
      const png = await canvas.convertToBlob({ type: 'image/png' });
      bytes += png.size;
      if (bytes > limits.pngBytes) {
        if (!images.length) throw new CaptureError('PNG 超出大小上限，请缩小窗口重试。');
        return { images, warning: '已到 PNG 大小上限，只保留了完成的分段。' };
      }
      images.push({ png, width: sheet.width, height: sheet.height });
    } finally {
      if (canvas) canvas.width = canvas.height = 0;
    }
  }
  return { images, warning: layout.partial ? '已达长度或像素上限，只保留了页面开头。' : '' };
}

// A random one-use channel transfers structured-cloned Blobs directly to our
// extension page. No screenshot history, URL payload, base64 queue or disk DB.
async function preview(job, result) {
  const channel = new BroadcastChannel(job.id);
  let timer;
  try {
    const ready = new Promise(resolve => {
      timer = setTimeout(() => resolve(false), 10000);
      channel.onmessage = e => { if (e.data === 'ready') resolve(true); };
    });
    await chrome.tabs.create({
      windowId: job.tab.windowId,
      url: chrome.runtime.getURL('preview.html#' + job.id),
    });
    if (!await ready) throw new CaptureError('预览打开超时，请重试。');
    channel.postMessage(result);
  } finally {
    clearTimeout(timer);
    channel.close();
  }
}

async function run(tab) {
  if (running) {
    running.cancelled = true;
    return;
  }
  const job = running = { tab, id: crypto.randomUUID(), start: performance.now() };
  const unsubscribe = stopOnChange(job);
  try {
    let result;
    try {
      result = await capture(job);
    } finally {
      if (job.documentId) {
        const restored = await inject(job, pageStep, 'restore').catch(() => null);
        // Escape or a page-side timeout can invalidate the last frame
        // while it is being encoded. Never publish a cancelled session.
        if (result && !restored?.restored) throw new CaptureError('截图已取消或原网页已关闭。');
      }
    }
    await check(job);
    await badge(tab.id, '', chrome.runtime.getManifest().action.default_title);
    unsubscribe();
    if (!job.cancelled) await preview(job, result);
  } catch (error) {
    const hint = error instanceof CaptureError ? error.message : '无法截取此页面，请检查网站访问权限或改用桌面滚动截图。';
    await badge(tab.id, job.cancelled ? '' : '!', job.cancelled ? '截图已取消 · 点击重新截图' : hint);
  } finally {
    unsubscribe();
    running = undefined;
  }
}

chrome.action.onClicked.addListener(run);
