import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { plan, drawTile, limits, CaptureError, bitmapScale } from '../plan.mjs';

function geometry(width = 1024, height = 3200, dpr = 1, w = 1024, h = 640) {
  return { width, height, dpr, viewWidth: w, viewHeight: h, innerWidth: w, innerHeight: h, inset: 0 };
}

test('MV3 toolbar and command share temporary site access', async () => {
  const manifest = JSON.parse(await readFile(new URL('../manifest.json', import.meta.url)));
  assert.equal(manifest.manifest_version, 3);
  assert.deepEqual(manifest.permissions.sort(), ['activeTab', 'scripting']);
  for (const key of ['host_permissions', 'optional_host_permissions', 'content_scripts', 'externally_connectable']) {
    assert.ok(!(key in manifest));
  }
  assert.ok(manifest.commands._execute_action.suggested_key.mac);
  assert.ok(manifest.commands._execute_action.suggested_key.default);
  assert.equal(manifest.action.default_popup, undefined);
});

test('no needless scroll for one screen and exact native resolution for small pages', () => {
  for (const dpr of [0.8, 1, 1.25, 1.5, 2, 3]) {
    const result = plan(geometry(1024, 640, dpr));
    assert.equal(result.frames, 1);
    assert.equal(result.width, Math.round(1024 * dpr));
    assert.equal(result.height, Math.round(640 * dpr));
    assert.ok(!result.partial);
    assert.ok(result.sheets[0].tiles[0].right && result.sheets[0].tiles[0].bottom);
  }
});

test('compositor dimensions override emulated DPR and reject wrong aspect', () => {
  const screen = geometry(1024, 1290, 2);
  assert.equal(bitmapScale({ width: 1024, height: 640 }, screen), 1);
  assert.equal(bitmapScale({ width: 2048, height: 1280 }, screen), 2);
  assert.throws(() => bitmapScale({ width: 1400, height: 640 }, screen), CaptureError);
});

test('last tile crops the already captured area and both scrollbars', () => {
  const screen = { ...geometry(1033, 647), innerWidth: 1039, innerHeight: 655 };
  const sheet = plan(screen).sheets[0];
  assert.equal(sheet.tiles.length, 4);
  const tile = sheet.tiles.at(-1);
  assert.deepEqual([tile.x, tile.y], [9, 7]);
  const image = { width: 1039, height: 655 };
  let rect;
  drawTile({ drawImage: (...args) => { rect = args; } }, image, sheet, tile,
    { ...screen, x: 9, y: 7 });
  assert.deepEqual(rect, [image, 1013, 631, 11, 9, 1022, 638, 11, 9]);
});

test('long pages are bounded and the retained area is always contiguous', () => {
  for (const size of [
    geometry(1024, 16200, 2), geometry(1800, 39000),
    geometry(1371, 3479, 1.25), geometry(5000, 96000, 1.5),
    geometry(640, 1000000000, 2, 640, 360), geometry(1400, 50000, 1, 700, 480),
    geometry(300, 200000, 1, 300, 13000), geometry(1024, 16400, 1, 1024, 900),
  ]) {
    const result = plan(size);
    assert.ok(result.frames > 0 && result.frames <= limits.frames);
    assert.ok(result.sheets.length <= limits.sheets);
    assert.ok(result.width * result.height <= limits.totalPixels);
    let pixels = 0, y = 0, x = 0;
    for (const sheet of result.sheets) {
      assert.ok(sheet.width * sheet.height <= limits.imagePixels);
      assert.ok(sheet.height <= limits.side && sheet.width <= limits.side);
      assert.equal(sheet.top, y);
      for (const { row, col, x: left, y: top } of sheet.tiles) {
        assert.equal(col.a, x);
        assert.equal(row.a, y);
        assert.ok(left <= col.start && left + size.viewWidth >= col.end);
        assert.ok(top <= row.start && top + size.viewHeight >= row.end);
        pixels += (col.b - col.a) * (row.b - row.a);
        x = col.b;
        if (x === sheet.width) { y = row.b; x = 0; }
      }
      assert.equal(x, 0);
      assert.equal(y, sheet.top + sheet.height);
    }
    assert.equal(pixels, result.width * result.height);
    assert.equal(result.partial, result.sheets.at(-1).tiles.at(-1).row.end < size.height);
    if (size.height >= 96000) assert.equal(result.partial, true);
  }
});

test('reject impossible geometry before allocating a canvas', () => {
  for (const bad of [
    { dpr: NaN }, { dpr: 0 }, { width: Infinity }, { height: -1 },
    { width: limits.side + 1 }, { viewWidth: 0 }, { innerWidth: 1023 },
    { innerHeight: 18000 }, { dpr: 5 }, { width: 10000, viewWidth: 32 },
    geometry(16000, 6000, 1, 1000, 5000), { dpr: 0.00001 },
  ]) {
    assert.throws(() => plan({ ...geometry(), ...bad }), CaptureError);
  }
});
