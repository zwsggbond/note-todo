// The desktop clipboard accepts at most 16 MP per decoded image.
export const limits = Object.freeze({
  side: 16384, imagePixels: 16_000_000, totalPixels: 64_000_000,
  frames: 60, sheets: 8, pngBytes: 48 * 1024 ** 2, copyBytes: 20 * 1024 ** 2,
  duration: 60_000, interval: 550,
});

export class CaptureError extends Error {}

// Adjacent frames overlap slightly to absorb subpixel scroll rounding. Each
// destination edge is rounded once in absolute coordinates, including the tail.
function axis(size, view, scale, count) {
  const spans = [];
  let start = 0;
  while (start < size && spans.length < count) {
    const last = start + view >= size;
    const end = last ? size : start + view - 2;
    spans.push({
      start, end, offset: Math.min(start, size - view),
      a: Math.round(start * scale), b: Math.round(end * scale),
    });
    start = end;
  }
  return spans;
}

export function plan({ width, height, viewWidth, viewHeight, innerWidth, innerHeight, dpr }) {
  if (![width, height, viewWidth, viewHeight, innerWidth, innerHeight].every(Number.isSafeInteger)
      || viewWidth < 32 || viewHeight < 32 || width < viewWidth || height < viewHeight
      || innerWidth < viewWidth || innerHeight < viewHeight || !Number.isFinite(dpr) || dpr <= 0) {
    throw new CaptureError('网页尺寸异常，请调整窗口后重试。');
  }
  if (width > limits.side || innerWidth * innerHeight * dpr ** 2 > limits.imagePixels
      || Math.max(innerWidth, innerHeight) * dpr > limits.side) {
    throw new CaptureError('页面过宽或窗口像素过多，请缩小窗口或调整网页缩放。');
  }

  // Keep native resolution for small pages. Prefer a single PNG when that
  // still allows one output pixel per CSS pixel on high-density displays.
  const fit = Math.min(Math.sqrt(limits.imagePixels / (width * height)),
    limits.side / width, limits.side / height);
  const scale = Math.min(dpr, Math.max(1, Math.floor(fit * 100) / 100));
  const pixels = Math.round(width * scale);
  const maxHeight = Math.min(limits.side, Math.floor(limits.imagePixels / pixels));
  const columns = axis(width, viewWidth, scale, limits.frames);
  if (columns.at(-1).end !== width) throw new CaptureError('页面过宽，无法在截图上限内完成一行。');

  const sheets = [];
  const rows = axis(height, viewHeight, scale, Math.floor(limits.frames / columns.length));
  let bottom = 0, cssBottom = 0, frames = 0;
  for (const row of rows) {
    if (row.b * pixels > limits.totalPixels) break;
    let sheet = sheets.at(-1);
    if (!sheet || row.b - sheet.top > maxHeight) {
      if (sheets.length === limits.sheets) break;
      if (row.b - row.a > maxHeight) throw new CaptureError('网页过宽，请调整缩放后重试。');
      sheet = { top: row.a, width: pixels, height: 0, tiles: [] };
      sheets.push(sheet);
    }
    for (const col of columns) {
      sheet.tiles.push({ col, row, x: col.offset, y: row.offset,
        right: col.end === width, bottom: row.end === height });
      frames++;
    }
    sheet.height = row.b - sheet.top;
    bottom = row.b;
    cssBottom = row.end;
  }
  if (!sheets.length || !pixels || !bottom) {
    throw new CaptureError('无法在像素上限内完成首行，请调整网页缩放或窗口尺寸。');
  }
  return { sheets, frames, height: bottom, width: pixels, partial: cssBottom < height };
}

// A browser may capture at its compositor scale instead of the page's DPR
// (for example, when display emulation is active). Never invent extra detail.
export function bitmapScale(image, screen) {
  const { innerWidth, innerHeight, dpr } = screen;
  const ratio = image.width / innerWidth;
  if (Math.abs(image.height - innerHeight * ratio) > 2 + ratio) {
    throw new CaptureError('截图与窗口的宽高比不符，请关闭设备模拟或调整窗口后重试。');
  }
  return Math.abs(image.width - innerWidth * dpr) <= 2
      && Math.abs(image.height - innerHeight * dpr) <= 2 ? dpr : ratio;
}

export function drawTile(ctx, image, sheet, tile, screen) {
  const { col, row } = tile;
  const sx = image.width / screen.innerWidth, sy = image.height / screen.innerHeight;
  // scrollX/Y are the actual positions after snapping to device pixels.
  const left = Math.round((col.start - screen.x + screen.inset) * sx);
  const top = Math.round((row.start - screen.y) * sy);
  const right = Math.round((col.end - screen.x + screen.inset) * sx);
  const bottom = Math.round((row.end - screen.y) * sy);
  if (left < -1 || top < -1 || right > image.width + 1 || bottom > image.height + 1
      || image.width * image.height > limits.imagePixels) {
    throw new CaptureError('截图比例或窗口位置发生变化，请保持缩放和窗口大小不变。');
  }
  const x = Math.max(0, left), y = Math.max(0, top);
  ctx.drawImage(image, x, y, Math.min(image.width, right) - x, Math.min(image.height, bottom) - y,
    col.a, row.a - sheet.top, col.b - col.a, row.b - row.a);
}
