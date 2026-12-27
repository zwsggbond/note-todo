//! Match moving page content, not wheel events. A stationary side panel
//! needs its own seam even when the document displacement is unambiguous.
use std::{collections::HashMap, ops::Range, ptr, slice};

const MAX_PIXELS: usize = 32_000_000;
const SAMPLES: usize = 48;
type Row = [u8; SAMPLES];

fn sample(bytes: &[u8], width: usize) -> Vec<Row> {
    bytes
        .chunks_exact(width * 4)
        .map(|line| {
            std::array::from_fn(|i| {
                // Skip the outermost pixels (scroll bars and borders).
                let x = (i + 1) * width / (SAMPLES + 1);
                let p = &line[x * 4..];
                ((u16::from(p[0]) + 2 * u16::from(p[1]) + u16::from(p[2])) / 4) as u8
            })
        })
        .collect()
}

fn different(a: &Row, b: &Row) -> bool {
    a.iter()
        .zip(b)
        .filter(|(x, y)| x.abs_diff(**y) > 12)
        .nth(1)
        .is_some()
}

#[derive(Debug, PartialEq)]
struct Alignment {
    shift: usize,
    seam: usize,
    motion: Range<usize>,
}

// Return vertical displacement and a seam inside the reliable overlap.
// Ignore repeated (e.g. blank) rows and reject ambiguous periodic motion.
fn align(old: &[Row], new: &[Row]) -> Result<Option<Alignment>, i32> {
    let h = old.len();
    let moved: Vec<_> = (0..h).map(|i| different(&old[i], &new[i])).collect();
    let mut changes = (0..h).filter(|&i| moved[i]);
    let (Some(first), Some(last)) = (changes.next(), changes.next_back()) else {
        return Ok(None);
    };
    let max_shift = h - (h / 5).max(10);
    let mut votes = vec![0usize; max_shift + 1];
    // A strip can straddle a menu divider. Fixed icons would otherwise spoil
    // both the row hash and the overlap check for the scrolling part.
    let moving_column = |x: &usize| old.iter().zip(new).any(|(a, b)| a[*x] != b[*x]);
    let mut moving = (0..SAMPLES).filter(moving_column);
    let left = moving.next().ok_or(-1)?;
    let right = moving.next_back().unwrap_or(left) + 1;
    let span = right - left;
    let count = span.div_ceil(SAMPLES / 4);
    let strips = || (0..count).map(|i| left + i * span / count..left + (i + 1) * span / count);
    // An animated cursor, timestamp or video in one strip should not
    // invalidate matches elsewhere. Vote only where the strip itself moved.
    for span in strips() {
        let mut index: HashMap<&[u8], Vec<usize>> = HashMap::new();
        for i in 0..h {
            if moved[i] && old[i][span.clone()] != new[i][span.clone()] {
                index.entry(&old[i][span.clone()]).or_default().push(i);
            }
        }
        for (i, row) in new.iter().enumerate() {
            if !moved[i] || old[i][span.clone()] == row[span.clone()] {
                continue;
            }
            if let Some(ys) = index.get(&row[span.clone()]) {
                if ys.len() > 16 {
                    continue;
                }
                for &y in ys {
                    if y > i && y - i <= max_shift {
                        votes[y - i] += 1;
                    }
                }
            }
        }
    }
    let (shift, &best) = votes
        .iter()
        .enumerate()
        .max_by_key(|(_, v)| **v)
        .ok_or(-1)?;
    if best < 4
        || votes.iter().enumerate().any(|(i, &v)| {
            i != shift && v * 2 >= best && v * (h - shift) * 10 >= best * (h - i) * 9
        })
    {
        return Err(-1);
    }
    let mut good = Vec::new();
    let mut bad = 0;
    for i in 0..h - shift {
        if !moved[i] || !moved[i + shift] {
            continue;
        }
        let conflicts = strips()
            .filter(|span| {
                span.clone()
                    .any(|x| old[i + shift][x].abs_diff(new[i][x]) > 12)
            })
            .count();
        if conflicts >= 2 || conflicts == count {
            bad += 1;
        } else {
            good.push(i);
        }
    }
    if good.len() < 4 || bad * 4 > good.len() {
        return Err(-1);
    }
    Ok(Some(Alignment {
        shift,
        seam: good[good.len() / 2],
        motion: first..last + 1,
    }))
}

struct Sidebar {
    bytes: Range<usize>,
    // Row in the original viewport to extend as the document grows.
    gap: usize,
}

// Find a stretchable background row, preserving vertical rules and leaving
// bottom controls anchored. Ignore a thin sliver of desktop outside a window.
fn background_gap(
    frame: &[u8],
    stride: usize,
    bytes: Range<usize>,
    motion: Range<usize>,
) -> Option<usize> {
    let h = frame.len() / stride;
    let margin = (bytes.len() / 4 / 24) * 4;
    let inner = if bytes.start == 0 {
        margin..bytes.end
    } else {
        bytes.start..stride - margin
    };
    let row = |y: usize| &frame[y * stride + inner.start..y * stride + inner.end];
    let mut detail = 0;
    let mut run = 0;
    let mut best = 0;
    let mut gap = 0;
    for y in 1..h {
        if row(y) != row(y - 1) {
            if motion.contains(&y) {
                detail += 1;
            }
            run = 0;
        } else if y >= h / 2 {
            run += 1;
            if run > best {
                best = run;
                gap = y - run / 2;
            }
        }
    }
    // A blank gutter below a fixed header is not evidence of a sidebar.
    (detail >= 4 && best >= 3).then_some(gap)
}

struct Undo {
    at: usize,
    tail: Vec<u8>,
    rows: Vec<Row>,
    sides: Vec<Sidebar>,
}
pub struct Stitch {
    width: usize,
    pixels: Vec<u8>,
    rows: Vec<Row>,
    sides: Vec<Sidebar>,
    undo: Option<Undo>,
}

impl Stitch {
    fn sidebars(&self, frame: &[u8], motion: Range<usize>) -> Vec<Sidebar> {
        const MIN_PANEL_BYTES: usize = 4 * 4; // Ignore borders thinner than four pixels.
        let stride = self.width * 4;
        let added = (self.pixels.len() - frame.len()) / stride;
        let mut sides = Vec::new();
        for right in [false, true] {
            let previous = self.sides.iter().find(|s| (s.bytes.start != 0) == right);
            // Only the first pair still has two complete original viewports.
            // Later frames can narrow a panel if content enters a blank margin.
            if added > 0 && previous.is_none() {
                continue;
            }
            let mut bytes = previous.map_or(0..stride, |s| s.bytes.clone());
            for (y, new) in frame.chunks_exact(stride).enumerate() {
                let old_y = if previous.is_some_and(|s| y >= s.gap) {
                    y + added
                } else {
                    y
                };
                let old = &self.pixels[old_y * stride..][..stride];
                if old[bytes.clone()] == new[bytes.clone()] {
                    continue;
                }
                let pixels = old[bytes.clone()]
                    .chunks(4)
                    .zip(new[bytes.clone()].chunks(4));
                if right {
                    let matching = pixels.rev().take_while(|(a, b)| a == b).count();
                    bytes.start = stride - matching * 4;
                } else {
                    bytes.end = pixels.take_while(|(a, b)| a == b).count() * 4;
                }
                if bytes.len() < MIN_PANEL_BYTES {
                    break;
                }
            }
            if bytes.len() < MIN_PANEL_BYTES {
                continue;
            }
            if let Some(gap) = previous
                .map(|s| s.gap)
                .or_else(|| background_gap(frame, stride, bytes.clone(), motion.clone()))
            {
                sides.push(Sidebar { bytes, gap });
            }
        }
        sides
    }

    fn push(&mut self, frame: &[u8]) -> i32 {
        let stride = self.width * 4;
        let current = sample(frame, self.width);
        let Alignment {
            shift,
            seam,
            motion,
        } = match align(&self.rows, &current) {
            Ok(Some(pair)) => pair,
            Ok(None) => return 0,
            Err(code) => return code,
        };
        let extra = stride * shift;
        if self.pixels.len() + extra > MAX_PIXELS * 4 {
            return -2;
        }
        let sides = self.sidebars(frame, motion);
        let base = self.pixels.len() - frame.len();
        let cut = seam + shift;
        // Roll back from the earliest seam, including any bottom controls.
        let first = sides.iter().map(|s| s.gap).fold(cut, usize::min);
        let at = base + first * stride;
        if self.pixels.capacity() - self.pixels.len() < extra {
            let reserve = extra
                .max(4 * 1024 * 1024)
                .min(MAX_PIXELS * 4 - self.pixels.len());
            if self.pixels.try_reserve_exact(reserve).is_err() {
                return -2;
            }
        }
        let undo = Undo {
            at,
            tail: self.pixels[at..].to_vec(),
            rows: std::mem::replace(&mut self.rows, current),
            sides: std::mem::replace(&mut self.sides, sides),
        };
        self.pixels.truncate(base + cut * stride);
        self.pixels.extend_from_slice(&frame[seam * stride..]);
        for side in &self.sides {
            // Keep the menu above the gap, extend one quiet row, then move
            // the footer down. Read from the rollback tail, never a new copy.
            for y in cut.min(side.gap)..self.rows.len() + shift {
                let old_y = y.min(side.gap).max(y.saturating_sub(shift));
                let src = (old_y - first) * stride + side.bytes.start;
                let dst = base + y * stride + side.bytes.start;
                self.pixels[dst..dst + side.bytes.len()]
                    .copy_from_slice(&undo.tail[src..src + side.bytes.len()]);
            }
        }
        self.undo = Some(undo);
        shift as i32
    }
}

#[no_mangle]
pub unsafe extern "C" fn cbn_stitch_new(
    bgra: *const u8,
    len: usize,
    width: u32,
    height: u32,
) -> *mut Stitch {
    if bgra.is_null()
        || width < 16
        || height < 16
        || height > 65536
        || u64::from(width) * u64::from(height) > 16_000_000
        || len != width as usize * height as usize * 4
    {
        return ptr::null_mut();
    }
    let width = width as usize;
    let pixels = unsafe { slice::from_raw_parts(bgra, len) }.to_vec();
    Box::into_raw(Box::new(Stitch {
        width,
        rows: sample(&pixels, width),
        sides: Vec::new(),
        pixels,
        undo: None,
    }))
}
#[no_mangle]
pub unsafe extern "C" fn cbn_stitch_push(handle: *mut Stitch, bgra: *const u8, len: usize) -> i32 {
    let Some(s) = (unsafe { handle.as_mut() }) else {
        return -1;
    };
    if bgra.is_null() || len != s.rows.len() * s.width * 4 {
        return -1;
    }
    s.push(unsafe { slice::from_raw_parts(bgra, len) })
}
#[no_mangle]
pub unsafe extern "C" fn cbn_stitch_undo(handle: *mut Stitch) -> i32 {
    let Some(s) = (unsafe { handle.as_mut() }) else {
        return 0;
    };
    let Some(u) = s.undo.take() else { return 0 };
    s.pixels.truncate(u.at);
    s.pixels.extend_from_slice(&u.tail);
    s.rows = u.rows;
    s.sides = u.sides;
    1
}
#[no_mangle]
pub unsafe extern "C" fn cbn_stitch_pixels(handle: *const Stitch, height: *mut u32) -> *const u8 {
    let (Some(s), Some(h)) = (unsafe { handle.as_ref() }, unsafe { height.as_mut() }) else {
        return ptr::null();
    };
    *h = (s.pixels.len() / (s.width * 4)) as u32;
    s.pixels.as_ptr()
}
#[no_mangle]
pub unsafe extern "C" fn cbn_stitch_free(handle: *mut Stitch) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn page(start: usize, lines: usize) -> Vec<u8> {
        let mut image = vec![255; 64 * 4 * lines];
        for (i, row) in image.chunks_mut(64 * 4).enumerate() {
            if i < 7 || i >= lines - 6 {
                row.fill(48);
                continue;
            }
            for (x, p) in row.chunks_mut(4).enumerate() {
                p.fill(((x * 31 + (i + start) * 53 + (i + start) * x) % 251) as u8)
            }
        }
        image
    }
    #[test]
    fn scroll_with_fixed_bars_undo_and_recover() {
        unsafe {
            let start = page(0, 120);
            let s = cbn_stitch_new(start.as_ptr(), start.len(), 64, 120);
            assert!(!s.is_null());
            let push = |i| cbn_stitch_push(s, page(i, 120).as_ptr(), start.len());
            assert_eq!(push(0), 0);
            assert_eq!(push(36), 36);
            assert_eq!(push(80), 44);
            assert_eq!(push(80), 0);
            assert_eq!(push(72), -1);
            assert_eq!(push(190), -1);
            let mut h = 0;
            let bytes = cbn_stitch_pixels(s, &mut h);
            assert_eq!(h, 200);
            assert_eq!(slice::from_raw_parts(bytes, 64 * 4 * 200), page(0, 200));
            assert_eq!(cbn_stitch_undo(s), 1);
            assert_eq!(cbn_stitch_undo(s), 0);
            assert_eq!(push(74), 38);
            assert_eq!((*s).pixels, page(0, 194));
            cbn_stitch_free(s);
        }
    }
    // The scrolling document is bordered by stationary menu items, a vertical
    // divider and a bottom-aligned control. Only the space above the control
    // may grow. The menu boundary deliberately falls inside a sampling strip.
    fn dashboard(start: usize, height: usize, left: usize, right: usize) -> Vec<u8> {
        let mut image = page(start, height);
        for (y, line) in image.chunks_mut(64 * 4).enumerate() {
            for (x, pixel) in line.chunks_mut(4).enumerate() {
                if x < left || x >= 64 - right {
                    let value = if x + 1 == left || x == 64 - right {
                        160
                    } else if y < 7 || y >= height - 6 {
                        48
                    } else if y >= height - 13 {
                        80
                    } else if y < 81 && y % 12 < 8 {
                        (y + x) as u8
                    } else {
                        245
                    };
                    pixel.copy_from_slice(&[value, value, value, 255]);
                }
            }
        }
        image
    }

    #[test]
    fn fixed_menus_grow_only_in_the_blank_gap_and_undo_exactly() {
        for (left, right) in [(9, 0), (0, 11), (19, 10)] {
            let frame = |offset| dashboard(offset, 120, left, right);
            let first = frame(0);
            unsafe {
                let s = cbn_stitch_new(first.as_ptr(), first.len(), 64, 120);
                let push = |y| cbn_stitch_push(s, frame(y).as_ptr(), first.len());
                let check = |y: usize| {
                    let expected = dashboard(0, 120 + y, left, right);
                    assert!(
                        (*s).pixels == expected,
                        "left={left}, right={right}, scroll={y}"
                    );
                };
                assert_eq!(push(5), 5);
                check(5);
                assert_eq!(push(5), 0);
                assert_eq!(push(44), 39);
                check(44);
                assert_eq!(push(121), 77);
                check(121);
                assert_eq!(cbn_stitch_undo(s), 1);
                check(44);
                assert_eq!(push(88), 44);
                check(88);
                cbn_stitch_free(s);
            }
        }
    }

    #[test]
    fn later_content_can_enter_a_previously_blank_margin() {
        let document = |start, height| {
            let mut image = dashboard(start, height, 9, 0);
            for (y, row) in image.chunks_mut(64 * 4).enumerate() {
                if start + y < 153 || y >= height - 6 {
                    row[9 * 4..20 * 4].fill(255);
                }
            }
            image
        };
        unsafe {
            let first = document(0, 120);
            let s = cbn_stitch_new(first.as_ptr(), first.len(), 64, 120);
            let push = |start| cbn_stitch_push(s, document(start, 120).as_ptr(), first.len());
            assert_eq!(push(36), 36);
            assert_eq!(push(72), 36);
            assert!((*s).pixels == document(0, 192));
            assert_eq!(push(40), -1);
            assert_eq!(cbn_stitch_undo(s), 1);
            assert!((*s).pixels == document(0, 156));
            assert_eq!(push(60), 24);
            assert!((*s).pixels == document(0, 180));
            cbn_stitch_free(s);
        }
    }

    #[test]
    fn tolerate_a_changing_sidebar_and_refuse_unrelated_frames() {
        let start = page(0, 120);
        let mut next = page(41, 120);
        for row in next.chunks_mut(64 * 4) {
            row[..12 * 4].fill(127)
        }
        let old = sample(&start, 64);
        assert_eq!(align(&old, &sample(&next, 64)).unwrap().unwrap().shift, 41);
        assert_eq!(align(&old, &sample(&[0; 64 * 4 * 120], 64)), Err(-1));
    }
    #[test]
    fn reject_bad_sizes_and_repeated_stripes() {
        unsafe {
            let img = page(0, 100);
            assert!(cbn_stitch_new(img.as_ptr(), img.len() - 1, 64, 100).is_null());
            assert!(cbn_stitch_new(img.as_ptr(), img.len(), u32::MAX, u32::MAX).is_null());
            let periodic = |n| {
                (0..100)
                    .map(|i| [(((i + n) % 10) * 25) as u8; SAMPLES])
                    .collect::<Vec<_>>()
            };
            assert_eq!(align(&periodic(0), &periodic(4)), Err(-1));
        }
    }
}
