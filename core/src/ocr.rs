//! Geometry and text selection shared by the two offline recognition windows.
//! All coordinates stay in image pixels, including after scrolling and zooming.
use std::ffi::{c_char, CStr, CString};
use std::ptr;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl Rect {
    fn mid_y(self) -> f64 {
        self.y + self.height / 2.
    }
    fn right(self) -> f64 {
        self.x + self.width
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Stop {
    end: usize,
    right: f64,
}

struct Fragment {
    text: String,
    rect: Rect,
    stops: Vec<Stop>,
    row: usize,
}

fn units(c: char) -> f64 {
    if c.is_ascii() {
        1.
    } else {
        2.
    }
}

// Used for engines without character boxes. Keep combining marks, flags,
// variation selectors and joined emoji with their base.
fn estimated_stops(text: &str, rect: Rect) -> Vec<Stop> {
    let mut stops: Vec<Stop> = Vec::new();
    let mut width = 0.;
    let (mut joined, mut regional) = (false, false);
    for (i, c) in text.char_indices() {
        let flag = matches!(c, '\u{1f1e6}'..='\u{1f1ff}');
        let continuation = joined
            || (regional && flag)
            || matches!(c,
            '\u{300}'..='\u{36f}' | '\u{200d}' | '\u{fe00}'..='\u{fe0f}' | '\u{1f3fb}'..='\u{1f3ff}');
        joined = c == '\u{200d}';
        regional = flag && !regional;
        let end = i + c.len_utf8();
        if let Some(stop) = stops.last_mut().filter(|_| continuation) {
            stop.end = end;
        } else {
            width += units(c);
            stops.push(Stop { end, right: width });
        }
    }
    for stop in &mut stops {
        stop.right = rect.x + rect.width * stop.right / width;
    }
    stops
}

impl Fragment {
    fn new(text: String, rect: Rect, supplied: &[Stop]) -> Self {
        let mut last = Stop {
            end: 0,
            right: rect.x,
        };
        let valid = supplied.iter().all(|s| {
            let ok = s.end > last.end
                && text.is_char_boundary(s.end)
                && s.right > last.right
                && s.right <= rect.right() + 0.01;
            last = *s;
            ok
        }) && last.end == text.len()
            && (last.right - rect.right()).abs() < 0.01;
        let stops = if valid {
            supplied.to_vec()
        } else {
            estimated_stops(&text, rect)
        };
        Self {
            text,
            rect,
            stops,
            row: 0,
        }
    }

    fn hit(&self, x: f64) -> usize {
        self.stops
            .partition_point(|s| s.right <= x)
            .min(self.stops.len() - 1)
    }

    fn slice(&self, start: usize, end: usize) -> Piece<'_> {
        let left = if start == 0 {
            Stop {
                end: 0,
                right: self.rect.x,
            }
        } else {
            self.stops[start - 1]
        };
        let right = self.stops[end];
        Piece {
            text: &self.text[left.end..right.end],
            rect: Rect {
                x: left.right,
                width: right.right - left.right,
                ..self.rect
            },
            row: self.row,
        }
    }
}

#[derive(Clone, Copy)]
struct Piece<'a> {
    text: &'a str,
    rect: Rect,
    row: usize,
}

type Position = (usize, usize); // fragment, grapheme

#[derive(Default)]
pub struct Page {
    items: Vec<Fragment>,
    selection: Option<(Position, Position)>,
    marks: Vec<Rect>,
}

impl Page {
    fn finish(&mut self) {
        self.items
            .sort_by(|a, b| a.rect.mid_y().total_cmp(&b.rect.mid_y()));
        let (mut first, mut row) = (0, 0);
        while first < self.items.len() {
            let anchor = self.items[first].rect;
            let mut end = first + 1;
            while end < self.items.len()
                && self.items[end].rect.mid_y() - anchor.mid_y() <= anchor.height * 0.5
            {
                end += 1;
            }
            let group = &mut self.items[first..end];
            group.sort_by(|a, b| a.rect.x.total_cmp(&b.rect.x));
            for item in group {
                item.row = row;
            }
            first = end;
            row += 1;
        }
    }

    fn nearest(&self, x: f64, y: f64, strict: bool) -> Option<Position> {
        let mut best = None;
        let mut distance = f64::INFINITY;
        for (index, item) in self.items.iter().enumerate() {
            let r = item.rect;
            let dx = (r.x - x).max(x - r.right()).max(0.);
            let dy = (r.y - y).max(y - r.y - r.height).max(0.);
            if strict && (dy > r.height * 0.35 || dx > r.height * 0.6) {
                continue;
            }
            // Choose the reading line first, even if the pointer is in its trailing margin.
            let d = dy * 10000. + (y - r.mid_y()).abs() + dx;
            if d < distance {
                best = Some((index, item.hit(x)));
                distance = d;
            }
        }
        best
    }

    fn range(
        &self,
        x: f64,
        y: f64,
        to_x: f64,
        to_y: f64,
        action: u32,
    ) -> Option<(Position, Position)> {
        let last = self.items.len().checked_sub(1)?;
        if action == 2 {
            return Some(((0, 0), (last, self.items[last].stops.len() - 1)));
        }
        if action > 2 {
            return None;
        }
        let a = self.nearest(x, y, true)?;
        if action == 1 {
            return Some(((a.0, 0), (a.0, self.items[a.0].stops.len() - 1)));
        }
        let b = self.nearest(to_x, to_y, false)?;
        Some((a.min(b), a.max(b)))
    }

    fn pieces(&self, selected: bool) -> impl Iterator<Item = Piece<'_>> {
        let range = if selected {
            self.selection
        } else {
            self.range(0., 0., 0., 0., 2)
        };
        range.into_iter().flat_map(move |(a, b)| {
            (a.0..=b.0).map(move |i| {
                let item = &self.items[i];
                item.slice(
                    if i == a.0 { a.1 } else { 0 },
                    if i == b.0 { b.1 } else { item.stops.len() - 1 },
                )
            })
        })
    }

    fn select(&mut self, x: f64, y: f64, to_x: f64, to_y: f64, action: u32) -> usize {
        let range = self.range(x, y, to_x, to_y, action);
        if self.selection != range {
            self.selection = range;
            let mut marks = std::mem::take(&mut self.marks);
            marks.clear();
            marks.extend(self.pieces(true).map(|piece| piece.rect));
            self.marks = marks;
        }
        self.marks.len()
    }

    fn text(&self, selected: bool) -> Option<String> {
        let mut pieces = self.pieces(selected);
        let first = pieces.next()?;
        let mut previous = first.row;
        let mut output = first.text.to_owned();
        for piece in pieces {
            output.push(if previous == piece.row { ' ' } else { '\n' });
            output.push_str(piece.text);
            previous = piece.row;
        }
        Some(output)
    }
}

// See include/clipboard_notes.h for handle ownership and buffer lifetimes.
#[no_mangle]
pub extern "C" fn cbn_ocr_new() -> *mut Page {
    Box::into_raw(Box::default())
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_add(
    page: *mut Page,
    text: *const c_char,
    rect: Rect,
    stops: *const Stop,
    count: usize,
) {
    let Some(page) = page.as_mut() else { return };
    if text.is_null()
        || ![rect.x, rect.y, rect.width, rect.height]
            .iter()
            .all(|x| x.is_finite())
        || rect.width <= 0.
        || rect.height <= 0.
    {
        return;
    }
    let Ok(text) = CStr::from_ptr(text).to_str() else {
        return;
    };
    if text.trim().is_empty() {
        return;
    }
    let supplied = if stops.is_null() || count > text.len() {
        &[]
    } else {
        std::slice::from_raw_parts(stops, count)
    };
    page.items
        .push(Fragment::new(text.to_string(), rect, supplied));
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_finish(page: *mut Page) {
    if let Some(page) = page.as_mut() {
        page.selection = None;
        page.marks.clear();
        page.finish();
    }
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_select(
    page: *mut Page,
    x: f64,
    y: f64,
    to_x: f64,
    to_y: f64,
    action: u32,
) -> usize {
    page.as_mut()
        .map_or(0, |p| p.select(x, y, to_x, to_y, action))
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_highlights(page: *const Page, count: *mut usize) -> *const Rect {
    let (Some(page), Some(count)) = (page.as_ref(), count.as_mut()) else {
        return ptr::null();
    };
    *count = page.marks.len();
    page.marks.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_text(page: *const Page, selected: i32) -> *mut c_char {
    page.as_ref()
        .and_then(|p| p.text(selected != 0))
        .and_then(|s| CString::new(s).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
pub unsafe extern "C" fn cbn_ocr_free(page: *mut Page) {
    if !page.is_null() {
        drop(Box::from_raw(page));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(lines: &[(&str, f64, f64, f64)]) -> Page {
        let mut p = Page::default();
        for &(text, x, y, width) in lines {
            p.items.push(Fragment::new(
                text.to_string(),
                Rect {
                    x,
                    y,
                    width,
                    height: 20.,
                },
                &[],
            ));
        }
        p.finish();
        p
    }

    #[test]
    fn select_and_reverse_across_rows() {
        let mut p = page(&[
            ("第三行", 0., 60., 60.),
            ("项目报告", 0., 30., 80.),
            ("明天", 0., 0., 40.),
            ("提交", 60., 0., 40.),
        ]);
        assert_eq!(p.select(70., 10., 50., 40., 0), 2);
        assert_eq!(p.text(true).unwrap(), "提交\n项目报");
        assert_eq!(p.marks[1].width, 60.);
        p.select(50., 40., 70., 10., 0);
        assert_eq!(p.text(true).unwrap(), "提交\n项目报");
        assert_eq!(p.select(500., 30., 500., 30., 0), 0);
        assert_eq!(p.select(0., 0., 0., 0., 2), 4);
        assert_eq!(p.select(0., 0., 0., 0., 3), 0);
        assert!(p.text(true).is_none());
    }

    #[test]
    fn use_grapheme_edges_and_safe_fallback() {
        let mut p = Page::default();
        let rect = Rect {
            x: 0.,
            y: 0.,
            width: 100.,
            height: 20.,
        };
        p.items.push(Fragment::new(
            "iW".to_owned(),
            rect,
            &[
                Stop { end: 1, right: 10. },
                Stop {
                    end: 2,
                    right: 100.,
                },
            ],
        ));
        p.select(20., 10., 23., 10., 0);
        assert_eq!(p.text(true).unwrap(), "W");
        let item = Fragment::new(
            "👩‍💻中e\u{301}".to_owned(),
            rect,
            &[Stop {
                end: 1,
                right: 100.,
            }],
        );
        assert_eq!(item.stops.len(), 3);
        assert_eq!(item.slice(0, 0).text, "👩‍💻");
        assert_eq!(item.slice(2, 2).text, "e\u{301}");
    }
}
