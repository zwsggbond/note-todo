//! C ABI 导出接口

use crate::error::CbnErrorCode;
use crate::models::{ClipboardEntry, Note};
use crate::storage::{HistoryScope, Storage};
use std::ffi::{c_char, c_void, CStr};
use std::ptr;

/// 核心实例句柄
pub struct CbnCore {
    storage: Storage,
    locator: Option<std::path::PathBuf>,
}

/// 初始化核心
/// 
/// # Safety
/// 
/// `db_path` 必须是有效的 null-terminated UTF-8 字符串。
/// 返回的指针必须由 `cbn_destroy` 释放。
#[no_mangle]
pub unsafe extern "C" fn cbn_init(db_path: *const c_char) -> *mut c_void {
    if db_path.is_null() {
        return ptr::null_mut();
    }
    
    let path_str = match CStr::from_ptr(db_path).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    
    let storage = match Storage::new(path_str) {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    
    let core = Box::new(CbnCore { storage, locator: None });
    Box::into_raw(core) as *mut c_void
}

/// Open the saved location, retaining the legacy default on first launch.
/// # Safety
/// `default_path` must be a valid NUL-terminated UTF-8 file path.
#[no_mangle]
pub unsafe extern "C" fn cbn_init_managed(default_path: *const c_char) -> *mut c_void {
    use rusqlite::OptionalExtension;
    if default_path.is_null() { return ptr::null_mut(); }
    let Ok(value) = CStr::from_ptr(default_path).to_str() else { return ptr::null_mut(); };
    let default = std::path::Path::new(value);
    let Some(parent) = default.parent() else { return ptr::null_mut(); };
    let locator = parent.join("storage-location.sqlite");
    let path = if locator.exists() {
        let result = (|| -> rusqlite::Result<Option<String>> {
            let config = rusqlite::Connection::open(&locator)?;
            config.execute_batch("CREATE TABLE IF NOT EXISTS location (id INTEGER PRIMARY KEY CHECK(id=1), path TEXT NOT NULL);")?;
            config.query_row("SELECT path FROM location WHERE id=1", [], |r| r.get(0)).optional()
        })();
        match result {
            Ok(Some(path)) => {
                // Missing external volumes must not silently create an empty database.
                if !std::path::Path::new(&path).is_file() { return ptr::null_mut(); }
                path
            },
            Ok(None) => value.to_owned(),
            Err(_) => return ptr::null_mut(),
        }
    } else { value.to_owned() };
    let storage = match Storage::new(path) { Ok(s) => s, Err(e) => { eprintln!("Storage initialization failed: {e}"); return ptr::null_mut(); } };
    Box::into_raw(Box::new(CbnCore { storage, locator: Some(locator) })) as *mut c_void
}

/// # Safety
/// `handle` must be a live core handle; caller frees the returned string.
#[no_mangle]
pub unsafe extern "C" fn cbn_storage_path(handle: *mut c_void) -> *mut c_char {
    if handle.is_null() { return ptr::null_mut(); }
    (&*(handle as *mut CbnCore)).storage.path()
        .and_then(|s| std::ffi::CString::new(s).ok()).map_or(ptr::null_mut(), |s| s.into_raw())
}

/// # Safety
/// Handle must be live and directory a NUL-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn cbn_move_storage(handle: *mut c_void, directory: *const c_char) -> CbnErrorCode {
    if handle.is_null() || directory.is_null() { return CbnErrorCode::InvalidArgument; }
    let core = &*(handle as *mut CbnCore);
    let Some(locator) = &core.locator else { return CbnErrorCode::InvalidArgument; };
    let Ok(directory) = CStr::from_ptr(directory).to_str() else { return CbnErrorCode::InvalidArgument; };
    match core.storage.relocate(std::path::Path::new(directory), locator) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 销毁核心
/// 
/// # Safety
/// 
/// `handle` 必须是 `cbn_init` 返回的有效指针。
#[no_mangle]
pub unsafe extern "C" fn cbn_destroy(handle: *mut c_void) {
    if !handle.is_null() {
        let _ = Box::from_raw(handle as *mut CbnCore);
    }
}

/// 添加剪贴板文本
/// 
/// # Safety
/// 
/// `handle` 必须是有效的核心句柄。
/// `text` 必须是有效的 null-terminated UTF-8 字符串。
#[no_mangle]
pub unsafe extern "C" fn cbn_add_clipboard_text(
    handle: *mut c_void,
    text: *const c_char,
    source_app: *const c_char,
) -> CbnErrorCode {
    if handle.is_null() || text.is_null() {
        return CbnErrorCode::InvalidArgument;
    }
    
    let core = &*(handle as *mut CbnCore);
    let text_str = match CStr::from_ptr(text).to_str() {
        Ok(s) => s,
        Err(_) => return CbnErrorCode::InvalidArgument,
    };
    
    let source = if source_app.is_null() {
        None
    } else {
        CStr::from_ptr(source_app).to_str().ok().map(|s| s.to_string())
    };
    
    let mut entry = ClipboardEntry::new_text(text_str, source);
    entry.body = Some(text_str.to_string());
    
    match core.storage.add_clipboard_entry(&entry) {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// Store a PNG encoded as base64 by the native clipboard reader.
///
/// # Safety
/// `handle` must be a valid core handle and `payload` a NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn cbn_add_clipboard_image(handle: *mut c_void, payload: *const c_char) -> CbnErrorCode {
    if handle.is_null() || payload.is_null() { return CbnErrorCode::InvalidArgument; }
    let data = match CStr::from_ptr(payload).to_str() {
        Ok(s) if !s.is_empty() && s.len() <= 28_000_000 => s,
        _ => return CbnErrorCode::InvalidArgument,
    };
    let mut entry = ClipboardEntry::new_text(data, None);
    entry.kind = "image".into();
    entry.preview = "图片".into();
    entry.body = Some(data.into());
    match (&*(handle as *mut CbnCore)).storage.add_clipboard_entry(&entry) {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 裁剪未收藏剪贴板历史到指定数量。
#[no_mangle]
pub unsafe extern "C" fn cbn_trim_history(handle: *mut c_void, limit: i32) -> CbnErrorCode {
    if handle.is_null() || limit <= 0 {
        return CbnErrorCode::InvalidArgument;
    }
    let core = &*(handle as *mut CbnCore);
    match core.storage.trim_history(limit as usize) {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 创建便签
/// 
/// # Safety
/// 
/// `handle` 必须是有效的核心句柄。
/// `body` 必须是有效的 null-terminated UTF-8 字符串。
/// 返回的 ID 字符串必须由 `cbn_free_string` 释放。
#[no_mangle]
pub unsafe extern "C" fn cbn_create_note(
    handle: *mut c_void,
    body: *const c_char,
) -> *mut c_char {
    if handle.is_null() || body.is_null() {
        return ptr::null_mut();
    }
    
    let core = &*(handle as *mut CbnCore);
    let body_str = match CStr::from_ptr(body).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    
    let note = Note::new(body_str.to_string());
    
    if core.storage.save_note(&note).is_err() {
        return ptr::null_mut();
    }
    
    // 分配 C 字符串返回 ID
    let id = note.id;
    let c_str = match std::ffi::CString::new(id) {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    
    c_str.into_raw()
}

/// Save content without changing note order or window metadata.
///
/// # Safety
/// `handle` must be a valid core handle. `id` and `body` must be valid
/// null-terminated UTF-8 strings; embedded NUL cannot cross this C ABI.
#[no_mangle]
pub unsafe extern "C" fn cbn_save_note(
    handle: *mut c_void,
    id: *const c_char,
    body: *const c_char,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() || body.is_null() {
        return CbnErrorCode::InvalidArgument;
    }
    let (id, body) = match (CStr::from_ptr(id).to_str(), CStr::from_ptr(body).to_str()) {
        (Ok(id), Ok(body)) => (id, body),
        _ => return CbnErrorCode::InvalidArgument,
    };
    let core = &*(handle as *mut CbnCore);
    match core.storage.update_note_body(id, body) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// Set the paper color independently of note contents.
///
/// # Safety
/// `handle` must be a valid core handle. `id` and `color` must be valid
/// null-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn cbn_set_note_color(
    handle: *mut c_void,
    id: *const c_char,
    color: *const c_char,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() || color.is_null() {
        return CbnErrorCode::InvalidArgument;
    }
    let (id, color) = match (CStr::from_ptr(id).to_str(), CStr::from_ptr(color).to_str()) {
        (Ok(id), Ok(color)) => (id, color),
        _ => return CbnErrorCode::InvalidArgument,
    };
    let core = &*(handle as *mut CbnCore);
    match core.storage.update_note_color(id, color) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// Move a visible note before a visible target, or append for a null target.
///
/// # Safety
/// `handle` must be a valid core handle. `id` and non-null `before_id` must
/// be valid null-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn cbn_move_note(
    handle: *mut c_void,
    id: *const c_char,
    before_id: *const c_char,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() {
        return CbnErrorCode::InvalidArgument;
    }
    let id = match CStr::from_ptr(id).to_str() {
        Ok(id) => id,
        Err(_) => return CbnErrorCode::InvalidArgument,
    };
    let before_id = if before_id.is_null() {
        None
    } else {
        match CStr::from_ptr(before_id).to_str() {
            Ok(id) => Some(id),
            Err(_) => return CbnErrorCode::InvalidArgument,
        }
    };
    let core = &*(handle as *mut CbnCore);
    match core.storage.move_note(id, before_id) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// Borrowed, length-delimited UTF-8 fields valid only during the visitor call.
#[repr(C)]
pub struct CbnNoteView {
    pub id: *const u8,
    pub id_len: usize,
    pub body: *const u8,
    pub body_len: usize,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub always_on_top: i32,
    pub color: *const u8,
    pub color_len: usize,
}

/// Enumerate a snapshot without requiring a JSON parser in native frontends.
/// # Safety
/// The handle must be live. The callback must copy borrowed fields before returning,
/// must not unwind across C ABI, and must not destroy the handle.
#[no_mangle]
pub unsafe extern "C" fn cbn_visit_notes(
    handle: *mut c_void,
    visitor: Option<unsafe extern "C" fn(*mut c_void, *const CbnNoteView)>,
    context: *mut c_void,
) -> CbnErrorCode {
    let visitor = match visitor {
        Some(v) if !handle.is_null() => v,
        _ => return CbnErrorCode::InvalidArgument,
    };
    let notes = match (&*(handle as *mut CbnCore)).storage.get_visible_notes() {
        Ok(notes) => notes,
        Err(e) => return (&e).into(),
    };
    for note in notes {
        let view = CbnNoteView {
            id: note.id.as_ptr(), id_len: note.id.len(),
            body: note.body.as_ptr(), body_len: note.body.len(),
            x: note.x, y: note.y, width: note.width, height: note.height,
            always_on_top: i32::from(note.always_on_top),
            color: note.color.as_ptr(), color_len: note.color.len(),
        };
        visitor(context, &view);
    }
    CbnErrorCode::Success
}

/// Borrowed clipboard fields, valid for one visitor invocation only.
#[repr(C)]
pub struct CbnHistoryView {
    pub id: *const u8, pub id_len: usize,
    pub content: *const u8, pub content_len: usize,
    pub preview: *const u8, pub preview_len: usize,
    pub kind: *const u8, pub kind_len: usize,
    pub timestamp: i64,
    pub is_favorite: i32,
}

/// Search history without a platform JSON dependency.
/// # Safety
/// Handle/query must be valid; callback must copy fields, not unwind or destroy handle.
#[no_mangle]
pub unsafe extern "C" fn cbn_visit_history(
    handle: *mut c_void, query: *const c_char, limit: i32,
    visitor: Option<unsafe extern "C" fn(*mut c_void, *const CbnHistoryView)>, context: *mut c_void,
) -> CbnErrorCode {
    visit_history_scope(handle, query, limit, visitor, context, HistoryScope::Recent)
}

/// The main history list excludes favorites before loading bodies or applying the limit.
/// # Safety
/// Same borrowed-field and handle contract as `cbn_visit_history`.
#[no_mangle]
pub unsafe extern "C" fn cbn_visit_unstarred(
    handle: *mut c_void, query: *const c_char, limit: i32,
    visitor: Option<unsafe extern "C" fn(*mut c_void, *const CbnHistoryView)>, context: *mut c_void,
) -> CbnErrorCode {
    visit_history_scope(handle, query, limit, visitor, context, HistoryScope::Unstarred)
}

/// Visit only favorites, filtering before the result limit.
/// # Safety
/// Same borrowed-field and handle contract as `cbn_visit_history`.
#[no_mangle]
pub unsafe extern "C" fn cbn_visit_favorites(
    handle: *mut c_void, query: *const c_char, limit: i32,
    visitor: Option<unsafe extern "C" fn(*mut c_void, *const CbnHistoryView)>, context: *mut c_void,
) -> CbnErrorCode {
    visit_history_scope(handle, query, limit, visitor, context, HistoryScope::Favorites)
}

unsafe fn visit_history_scope(
    handle: *mut c_void, query: *const c_char, limit: i32,
    visitor: Option<unsafe extern "C" fn(*mut c_void, *const CbnHistoryView)>, context: *mut c_void,
    scope: HistoryScope,
) -> CbnErrorCode {
    let visitor = match visitor {
        Some(v) if !handle.is_null() && !query.is_null() && (1..=5000).contains(&limit) => v,
        _ => return CbnErrorCode::InvalidArgument,
    };
    let query = match CStr::from_ptr(query).to_str() {
        Ok(q) => q, Err(_) => return CbnErrorCode::InvalidArgument,
    };
    let storage = &(&*(handle as *mut CbnCore)).storage;
    let entries = match storage.search_history_scope(query, limit as usize, scope) {
        Ok(e) => e, Err(e) => return (&e).into(),
    };
    for entry in entries {
        let body = entry.body.as_deref().unwrap_or(&entry.preview);
        visitor(context, &CbnHistoryView {
            id: entry.id.as_ptr(), id_len: entry.id.len(),
            content: body.as_ptr(), content_len: body.len(),
            preview: entry.preview.as_ptr(), preview_len: entry.preview.len(),
            kind: entry.kind.as_ptr(), kind_len: entry.kind.len(),
            timestamp: entry.created_at, is_favorite: i32::from(entry.is_favorite),
        });
    }
    CbnErrorCode::Success
}

/// Save logical window geometry and pin state without changing content/order.
/// # Safety
/// The handle must be live and id must be a NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn cbn_save_note_window(
    handle: *mut c_void, id: *const c_char,
    x: f64, y: f64, width: f64, height: f64, always_on_top: i32,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() || !(0..=1).contains(&always_on_top) {
        return CbnErrorCode::InvalidArgument;
    }
    let id = match CStr::from_ptr(id).to_str() {
        Ok(id) => id,
        Err(_) => return CbnErrorCode::InvalidArgument,
    };
    match (&*(handle as *mut CbnCore)).storage.update_note_window(id, x, y, width, height, always_on_top != 0) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

// Escape every JSON control character, including NUL, before making a CString.
fn escape(s: &str) -> String {
    use std::fmt::Write;
    let mut result = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '\\' => result.push_str("\\\\"),
            '"' => result.push_str("\\\""),
            '\n' => result.push_str("\\n"),
            '\r' => result.push_str("\\r"),
            '\t' => result.push_str("\\t"),
            '\u{0000}'..='\u{001f}' => {
                write!(&mut result, "\\u{:04x}", ch as u32).expect("writing to String cannot fail");
            }
            _ => result.push(ch),
        }
    }
    result
}

/// 搜索历史
/// 
/// # Safety
/// 
/// `handle` 必须是有效的核心句柄。
/// `query` 必须是有效的 null-terminated UTF-8 字符串。
/// 返回的 JSON 字符串必须由 `cbn_free_string` 释放。
#[no_mangle]
pub unsafe extern "C" fn cbn_search_history(
    handle: *mut c_void,
    query: *const c_char,
    limit: i32,
) -> *mut c_char {
    search_history_scope(handle, query, limit, false)
}

/// Return favorite entries using the history JSON shape and ownership contract.
/// # Safety
/// Handle/query must be valid; free the returned string using `cbn_free_string`.
#[no_mangle]
pub unsafe extern "C" fn cbn_search_favorites(
    handle: *mut c_void, query: *const c_char, limit: i32,
) -> *mut c_char {
    search_history_scope(handle, query, limit, true)
}

unsafe fn search_history_scope(
    handle: *mut c_void, query: *const c_char, limit: i32, favorites_only: bool,
) -> *mut c_char {
    if handle.is_null() || query.is_null() {
        return ptr::null_mut();
    }
    
    let core = &*(handle as *mut CbnCore);
    let query_str = match CStr::from_ptr(query).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    
    let result = if favorites_only { core.storage.search_favorites(query_str, limit.max(1) as usize) }
                 else { core.storage.search_history(query_str, limit.max(1) as usize) };
    let entries = match result {
        Ok(e) => e,
        Err(_) => return ptr::null_mut(),
    };

    // 序列化为 JSON
    let json = entries.iter()
        .map(|e| format!(
            r#"{{"id":"{}","preview":"{}","timestamp":{},"content":"{}","isFavorite":{},"kind":"{}"}}"#,
            escape(&e.id),
            escape(&e.preview),
            e.created_at,
            escape(e.body.as_deref().unwrap_or(&e.preview)),
            e.is_favorite,
            escape(&e.kind)
        ))
        .collect::<Vec<_>>()
        .join(",");
    
    let result = format!("[{}]", json);
    let c_str = match std::ffi::CString::new(result) {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };

    c_str.into_raw()
}

/// 获取全部可见便签
///
/// # Safety
///
/// `handle` 必须是有效的核心句柄。
/// 返回的 JSON 字符串必须由 `cbn_free_string` 释放。
#[no_mangle]
pub unsafe extern "C" fn cbn_get_notes(handle: *mut c_void) -> *mut c_char {
    if handle.is_null() {
        return ptr::null_mut();
    }

    let core = &*(handle as *mut CbnCore);
    let notes = match core.storage.get_visible_notes() {
        Ok(n) => n,
        Err(_) => return ptr::null_mut(),
    };

    let json = notes.iter()
        .map(|n| format!(
            r#"{{"id":"{}","title":"{}","body":"{}","color":"{}"}}"#,
            escape(&n.id),
            escape(&n.title),
            escape(&n.body),
            escape(&n.color),
        ))
        .collect::<Vec<_>>()
        .join(",");

    let result = format!("[{}]", json);
    match std::ffi::CString::new(result) {
        Ok(s) => s.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Set a history entry's favorite state without changing its content or timestamp.
/// # Safety
/// Handle must be live, id must be NUL-terminated UTF-8, favorite must be 0 or 1.
#[no_mangle]
pub unsafe extern "C" fn cbn_set_history_favorite(
    handle: *mut c_void, id: *const c_char, favorite: i32,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() || !(0..=1).contains(&favorite) {
        return CbnErrorCode::InvalidArgument;
    }
    let id = match CStr::from_ptr(id).to_str() {
        Ok(id) if !id.is_empty() => id,
        _ => return CbnErrorCode::InvalidArgument,
    };
    match (&*(handle as *mut CbnCore)).storage.set_history_favorite(id, favorite != 0) {
        Ok(()) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 删除单条剪贴板历史。
///
/// # Safety
/// `handle` 必须有效，`id` 必须是以 null 结尾的 UTF-8 字符串。
#[no_mangle]
pub unsafe extern "C" fn cbn_delete_history_entry(handle: *mut c_void, id: *const c_char) -> CbnErrorCode {
    if handle.is_null() || id.is_null() { return CbnErrorCode::InvalidArgument; }
    let core = &*(handle as *mut CbnCore);
    let id = match CStr::from_ptr(id).to_str() {
        Ok(id) if !id.is_empty() => id,
        _ => return CbnErrorCode::InvalidArgument,
    };
    match core.storage.delete_history_entry(id) {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 删除便签
///
/// # Safety
///
/// `handle` 必须是有效的核心句柄。
/// `id` 必须是有效的 null-terminated UTF-8 字符串。
#[no_mangle]
pub unsafe extern "C" fn cbn_delete_note(
    handle: *mut c_void,
    id: *const c_char,
) -> CbnErrorCode {
    if handle.is_null() || id.is_null() {
        return CbnErrorCode::InvalidArgument;
    }

    let core = &*(handle as *mut CbnCore);
    let id_str = match CStr::from_ptr(id).to_str() {
        Ok(s) => s,
        Err(_) => return CbnErrorCode::InvalidArgument,
    };

    match core.storage.delete_note(id_str) {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}
/// 
/// # Safety
/// 
/// `handle` 必须是有效的核心句柄。
#[no_mangle]
pub unsafe extern "C" fn cbn_get_history_count(handle: *mut c_void) -> i64 {
    if handle.is_null() {
        return -1;
    }
    
    let core = &*(handle as *mut CbnCore);
    core.storage.get_history_count().unwrap_or(-1)
}

/// 释放字符串
///
/// # Safety
///
/// `ptr` 必须是 `cbn_create_note` 或其他返回字符串的函数返回的指针。
#[no_mangle]
pub unsafe extern "C" fn cbn_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        let _ = std::ffi::CString::from_raw(ptr);
    }
}

/// 清空剪贴板历史（保留收藏）
///
/// # Safety
///
/// `handle` 必须是有效的核心句柄。
#[no_mangle]
pub unsafe extern "C" fn cbn_clear_history(handle: *mut c_void) -> CbnErrorCode {
    if handle.is_null() {
        return CbnErrorCode::InvalidArgument;
    }
    let core = &*(handle as *mut CbnCore);
    match core.storage.clear_history() {
        Ok(_) => CbnErrorCode::Success,
        Err(e) => (&e).into(),
    }
}

/// 获取版本号
#[no_mangle]
pub extern "C" fn cbn_version() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    fn create_test_handle() -> *mut c_void {
        let path = CString::new(":memory:").unwrap();
        unsafe { cbn_init(path.as_ptr()) }
    }

    unsafe fn take_string(value: *mut c_char) -> String {
        assert!(!value.is_null());
        let result = CStr::from_ptr(value).to_str().unwrap().to_string();
        cbn_free_string(value);
        result
    }

    #[test]
    fn favorite_ffi_roundtrip_and_validation() {
        unsafe extern "C" fn collect(context: *mut c_void, row: *const CbnHistoryView) {
            let row = &*row;
            assert_eq!(row.is_favorite, 1);
            let ids = &mut *(context as *mut Vec<String>);
            ids.push(String::from_utf8_lossy(std::slice::from_raw_parts(row.id, row.id_len)).into_owned());
        }
        unsafe {
            let handle = create_test_handle();
            let empty = CString::new("").unwrap();
            let missing = CString::new("missing").unwrap();
            let chinese = CString::new("中文").unwrap();
            let absent = CString::new("absent").unwrap();
            let invalid = [0xFF_u8, 0];
            let text = CString::new("常用信息中文😀").unwrap();
            assert_eq!(cbn_add_clipboard_text(handle, text.as_ptr(), ptr::null()), CbnErrorCode::Success);
            let entry = (&*(handle as *mut CbnCore)).storage.search_history("", 1).unwrap().remove(0);
            let id = CString::new(entry.id).unwrap();
            for (h, key, value) in [(ptr::null_mut(), id.as_ptr(), 1), (handle, ptr::null(), 1),
                                    (handle, empty.as_ptr(), 1), (handle, id.as_ptr(), -1),
                                    (handle, id.as_ptr(), 2), (handle, invalid.as_ptr() as *const c_char, 1)] {
                assert_eq!(cbn_set_history_favorite(h, key, value), CbnErrorCode::InvalidArgument);
            }
            assert_eq!(cbn_set_history_favorite(handle, missing.as_ptr(), 1), CbnErrorCode::NotFound);
            assert_eq!(cbn_set_history_favorite(handle, id.as_ptr(), 1), CbnErrorCode::Success);
            let json = take_string(cbn_search_favorites(handle, chinese.as_ptr(), 1));
            assert!(json.contains("\"isFavorite\":true"));
            assert!(json.contains("常用信息中文😀"));
            assert_eq!(take_string(cbn_search_favorites(handle, absent.as_ptr(), 50)), "[]");
            let mut ids = Vec::<String>::new();
            let context = &mut ids as *mut _ as *mut c_void;
            assert_eq!(cbn_visit_unstarred(handle, empty.as_ptr(), 50, Some(collect), context), CbnErrorCode::Success);
            assert!(ids.is_empty());
            assert_eq!(cbn_visit_favorites(handle, empty.as_ptr(), 50, Some(collect), context), CbnErrorCode::Success);
            assert_eq!(ids, [id.to_str().unwrap()]);
            for (h, q, limit, visitor) in [(ptr::null_mut(), empty.as_ptr(), 1, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, ptr::null(), 1, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, empty.as_ptr(), 0, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, empty.as_ptr(), 5001, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, empty.as_ptr(), 1, None)] {
                assert_eq!(cbn_visit_favorites(h, q, limit, visitor, context), CbnErrorCode::InvalidArgument);
                assert_eq!(cbn_visit_unstarred(h, q, limit, visitor, context), CbnErrorCode::InvalidArgument);
            }
            assert_eq!(cbn_set_history_favorite(handle, id.as_ptr(), 0), CbnErrorCode::Success);
            assert_eq!(take_string(cbn_search_favorites(handle, empty.as_ptr(), 50)), "[]");
            assert_eq!(cbn_get_history_count(handle), 1);
            cbn_destroy(handle);
        }
    }

    #[test]
    fn native_history_snapshot_full_body_and_validation() {
        unsafe extern "C" fn collect(context: *mut c_void, row: *const CbnHistoryView) {
            let row = &*row;
            let output = &mut *(context as *mut Vec<(String, String, String, i64)>);
            let string = |ptr, len| String::from_utf8(std::slice::from_raw_parts(ptr, len).to_vec()).unwrap();
            output.push((string(row.content, row.content_len), string(row.preview, row.preview_len),
                string(row.kind, row.kind_len), row.timestamp));
        }
        unsafe {
            let handle = create_test_handle();
            let text = CString::new(format!("{}\n中文😀\t全文末尾", "long ".repeat(100))).unwrap();
            assert_eq!(cbn_add_clipboard_text(handle, text.as_ptr(), ptr::null()), CbnErrorCode::Success);
            let query = CString::new("全文末尾").unwrap();
            let mut rows: Vec<(String, String, String, i64)> = Vec::new();
            let context = &mut rows as *mut _ as *mut c_void;
            assert_eq!(cbn_visit_history(handle, query.as_ptr(), 50, Some(collect), context), CbnErrorCode::Success);
            assert_eq!(rows.len(), 1);
            assert_eq!(rows[0].0, text.to_str().unwrap());
            assert!(rows[0].1.len() < rows[0].0.len());
            assert_eq!(rows[0].2, "text");
            assert!(rows[0].3 > 0);
            let invalid = [0xffu8, 0];
            for (h, q, limit, callback) in [
                (ptr::null_mut(), query.as_ptr(), 50, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, ptr::null(), 50, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, query.as_ptr(), 0, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, query.as_ptr(), 5001, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, invalid.as_ptr() as *const c_char, 50, Some(collect as unsafe extern "C" fn(_, _))),
                (handle, query.as_ptr(), 50, None),
            ] {
                assert_eq!(cbn_visit_history(h, q, limit, callback, context), CbnErrorCode::InvalidArgument);
            }
            assert_eq!(rows.len(), 1);
            cbn_destroy(handle);
        }
    }

    #[test]
    fn native_note_window_snapshot_and_validation() {
        unsafe extern "C" fn collect(context: *mut c_void, view: *const CbnNoteView) {
            let view = &*view;
            let notes = &mut *(context as *mut Vec<(String, String, f64, i32)>);
            let id = String::from_utf8(std::slice::from_raw_parts(view.id, view.id_len).to_vec()).unwrap();
            let body = String::from_utf8(std::slice::from_raw_parts(view.body, view.body_len).to_vec()).unwrap();
            notes.push((id, body, view.width, view.always_on_top));
        }
        unsafe {
            let handle = create_test_handle();
            let body = CString::new("中文😀\n第二行").unwrap();
            let id = CString::new(take_string(cbn_create_note(handle, body.as_ptr()))).unwrap();
            let mut notes: Vec<(String, String, f64, i32)> = Vec::new();
            let context = &mut notes as *mut _ as *mut c_void;
            assert_eq!(cbn_visit_notes(ptr::null_mut(), Some(collect), context), CbnErrorCode::InvalidArgument);
            assert_eq!(cbn_visit_notes(handle, None, context), CbnErrorCode::InvalidArgument);
            assert_eq!(cbn_save_note_window(handle, id.as_ptr(), -1200.0, 30.0, 420.0, 300.0, 1), CbnErrorCode::Success);
            assert_eq!(cbn_visit_notes(handle, Some(collect), context), CbnErrorCode::Success);
            assert_eq!(notes, vec![(id.to_str().unwrap().into(), body.to_str().unwrap().into(), 420.0, 1)]);
            let before = take_string(cbn_get_notes(handle));
            for (x, width, top) in [(f64::NAN, 300.0, 0), (0.0, f64::INFINITY, 0), (0.0, 0.0, 0), (0.0, -1.0, 0), (0.0, 300.0, 2)] {
                assert_eq!(cbn_save_note_window(handle, id.as_ptr(), x, 0.0, width, 300.0, top), CbnErrorCode::InvalidArgument);
            }
            let missing = CString::new("missing").unwrap();
            assert_eq!(cbn_save_note_window(handle, missing.as_ptr(), 0.0, 0.0, 300.0, 300.0, 0), CbnErrorCode::NotFound);
            assert_eq!(take_string(cbn_get_notes(handle)), before);
            let updated = CString::new("edited").unwrap();
            assert_eq!(cbn_save_note(handle, id.as_ptr(), updated.as_ptr()), CbnErrorCode::Success);
            let saved = (&*(handle as *mut CbnCore)).storage.get_visible_notes().unwrap();
            assert_eq!((saved[0].x, saved[0].y, saved[0].width, saved[0].height), (-1200.0, 30.0, 420.0, 300.0));
            assert!(saved[0].always_on_top);
            cbn_destroy(handle);
        }
    }

    #[test]
    fn note_color_is_independent_of_edits_and_order() {
        unsafe {
            let handle = create_test_handle();
            let body = CString::new("first").unwrap();
            let id = CString::new(take_string(cbn_create_note(handle, body.as_ptr()))).unwrap();
            let next = CString::new(take_string(cbn_create_note(handle, body.as_ptr()))).unwrap();
            let edited = CString::new("edited").unwrap();
            for name in ["green", "yellow", "pink", "blue"] {
                let color = CString::new(name).unwrap();
                assert_eq!(cbn_set_note_color(handle, id.as_ptr(), color.as_ptr()), CbnErrorCode::Success);
                assert_eq!(cbn_save_note(handle, id.as_ptr(), edited.as_ptr()), CbnErrorCode::Success);
                let json = take_string(cbn_get_notes(handle));
                assert!(json.starts_with(&format!(r#"[{{"id":"{}""#, next.to_str().unwrap())));
                assert!(json.contains(&format!(r#""body":"edited","color":"{name}""#)));
            }
            let snapshot = take_string(cbn_get_notes(handle));
            let blue = CString::new("blue").unwrap();
            assert_eq!(cbn_set_note_color(handle, id.as_ptr(), ptr::null()), CbnErrorCode::InvalidArgument);
            assert_eq!(cbn_set_note_color(handle, id.as_ptr(), body.as_ptr()), CbnErrorCode::InvalidArgument);
            assert_eq!(cbn_set_note_color(handle, body.as_ptr(), blue.as_ptr()), CbnErrorCode::NotFound);
            assert_eq!(take_string(cbn_get_notes(handle)), snapshot);
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_save_and_move_notes() {
        unsafe {
            let handle = create_test_handle();
            assert!(!handle.is_null());
            let first = CString::new("first").unwrap();
            let second = CString::new("second").unwrap();
            let first_id = CString::new(take_string(cbn_create_note(handle, first.as_ptr()))).unwrap();
            let second_id = CString::new(take_string(cbn_create_note(handle, second.as_ptr()))).unwrap();
            let content = CString::new("标题\r\n第二行\n\t\"quoted\"\\").unwrap();
            assert_eq!(cbn_save_note(handle, first_id.as_ptr(), content.as_ptr()), CbnErrorCode::Success);
            let json = take_string(cbn_get_notes(handle));
            assert!(json.starts_with(&format!(r#"[{{"id":"{}""#, second_id.to_str().unwrap())));
            assert!(json.contains(r#""title":"标题","body":"标题\r\n第二行\n\t\"quoted\"\\""#));
            assert_eq!(cbn_move_note(handle, first_id.as_ptr(), second_id.as_ptr()), CbnErrorCode::Success);
            let json = take_string(cbn_get_notes(handle));
            assert!(json.starts_with(&format!(r#"[{{"id":"{}""#, first_id.to_str().unwrap())));
            assert_eq!(cbn_move_note(handle, first_id.as_ptr(), first_id.as_ptr()), CbnErrorCode::Success);
            assert_eq!(take_string(cbn_get_notes(handle)), json);
            assert_eq!(cbn_move_note(handle, first_id.as_ptr(), ptr::null()), CbnErrorCode::Success);
            let json = take_string(cbn_get_notes(handle));
            assert!(json.starts_with(&format!(r#"[{{"id":"{}""#, second_id.to_str().unwrap())));
            let empty = CString::new("").unwrap();
            assert_eq!(cbn_save_note(handle, first_id.as_ptr(), empty.as_ptr()), CbnErrorCode::Success);
            assert!(take_string(cbn_get_notes(handle)).contains(r#""title":"","body":"""#));
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_save_move_errors() {
        unsafe {
            let handle = create_test_handle();
            assert!(!handle.is_null());
            let body = CString::new("body").unwrap();
            let id = CString::new(take_string(cbn_create_note(handle, body.as_ptr()))).unwrap();
            let missing = CString::new("missing").unwrap();
            let invalid = [0xff_u8, 0];
            let invalid = invalid.as_ptr() as *const c_char;
            for (h, i, b) in [
                (ptr::null_mut(), id.as_ptr(), body.as_ptr()),
                (handle, ptr::null(), body.as_ptr()),
                (handle, id.as_ptr(), ptr::null()),
                (handle, invalid, body.as_ptr()),
                (handle, id.as_ptr(), invalid),
            ] {
                assert_eq!(cbn_save_note(h, i, b), CbnErrorCode::InvalidArgument);
            }
            for (h, i, target) in [
                (ptr::null_mut(), id.as_ptr(), ptr::null()),
                (handle, ptr::null(), ptr::null()),
                (handle, invalid, ptr::null()),
                (handle, id.as_ptr(), invalid),
            ] {
                assert_eq!(cbn_move_note(h, i, target), CbnErrorCode::InvalidArgument);
            }
            assert_eq!(cbn_save_note(handle, missing.as_ptr(), body.as_ptr()), CbnErrorCode::NotFound);
            assert_eq!(cbn_move_note(handle, missing.as_ptr(), ptr::null()), CbnErrorCode::NotFound);
            assert_eq!(cbn_move_note(handle, id.as_ptr(), missing.as_ptr()), CbnErrorCode::NotFound);
            assert_eq!(cbn_move_note(handle, missing.as_ptr(), missing.as_ptr()), CbnErrorCode::NotFound);
            let mut hidden = Note::new("hidden".into());
            hidden.visible = false;
            let hidden_id = CString::new(hidden.id.clone()).unwrap();
            (&*(handle as *mut CbnCore)).storage.save_note(&hidden).unwrap();
            assert_eq!(cbn_move_note(handle, hidden_id.as_ptr(), ptr::null()), CbnErrorCode::NotFound);
            assert_eq!(cbn_move_note(handle, id.as_ptr(), hidden_id.as_ptr()), CbnErrorCode::NotFound);
            assert!(cbn_create_note(handle, invalid).is_null());
            let json = take_string(cbn_get_notes(handle));
            assert!(json.contains(r#""body":"body""#));
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_notes_json_escapes_all_controls_in_every_field() {
        unsafe {
            let handle = create_test_handle();
            assert!(!handle.is_null());
            let text: String = (0..=31).map(|value| char::from(value)).collect();
            let text = format!("{}\\\"中文", text);
            // Include stored NUL: it must be encoded, not make CString creation fail.
            let mut note = Note::new(text.clone());
            note.id = text.clone();
            note.title = text.clone();
            note.color = text.clone();
            (&*(handle as *mut CbnCore)).storage.save_note(&note).unwrap();
            let escaped = r#"\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\u0008\t\n\u000b\u000c\r\u000e\u000f\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f\\\"中文"#;
            assert_eq!(take_string(cbn_get_notes(handle)), format!(
                r#"[{{"id":"{0}","title":"{0}","body":"{0}","color":"{0}"}}]"#, escaped
            ));
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_init_destroy() {
        let handle = create_test_handle();
        assert!(!handle.is_null());
        unsafe { cbn_destroy(handle) };
    }

    #[test]
    fn test_add_and_search() {
        let handle = create_test_handle();
        assert!(!handle.is_null());
        
        let text = CString::new("test content").unwrap();
        let result = unsafe { cbn_add_clipboard_text(handle, text.as_ptr(), ptr::null()) };
        assert_eq!(result, CbnErrorCode::Success);
        
        let query = CString::new("test").unwrap();
        let json_ptr = unsafe { cbn_search_history(handle, query.as_ptr(), 10) };
        assert!(!json_ptr.is_null());
        
        unsafe { cbn_free_string(json_ptr) };
        unsafe { cbn_destroy(handle) };
    }

    #[test]
    fn image_round_trip_and_duplicate_copy() {
        unsafe {
            let handle = create_test_handle();
            let png = CString::new("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=").unwrap();
            for _ in 0..2 {
                assert_eq!(cbn_add_clipboard_image(handle, png.as_ptr()), CbnErrorCode::Success);
            }
            let query = CString::new("图片").unwrap();
            let json = take_string(cbn_search_history(handle, query.as_ptr(), 10));
            assert!(json.contains(r#""kind":"image""#));
            assert!(json.contains(png.to_str().unwrap()));
            assert_eq!((&*(handle as *mut CbnCore)).storage.get_history_count().unwrap(), 1);
            assert_eq!(cbn_add_clipboard_image(handle, ptr::null()), CbnErrorCode::InvalidArgument);
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_search_history_preserves_full_text() {
        unsafe {
            let handle = create_test_handle();
            assert!(!handle.is_null());
            let text = format!("{}\r\n第二行\n\t\"quoted\"\\正文末尾", "a".repeat(200));
            let input = CString::new(text.clone()).unwrap();
            assert_eq!(
                cbn_add_clipboard_text(handle, input.as_ptr(), ptr::null()),
                CbnErrorCode::Success
            );
            // Search beyond the preview to verify the full body was persisted.
            let query = CString::new("正文末尾").unwrap();
            let json = take_string(cbn_search_history(handle, query.as_ptr(), 10));
            assert!(json.contains(r#"\r\n第二行\n\t\"quoted\"\\正文末尾"#));
            // SQLite's JSON parser checks validity and decodes the returned text.
            let parser = rusqlite::Connection::open_in_memory().unwrap();
            let (count, content, preview, favorite_type): (i64, String, String, String) = parser.query_row(
                "SELECT json_array_length(?1), json_extract(?1, '$[0].content'),
                        json_extract(?1, '$[0].preview'), json_type(?1, '$[0].isFavorite')",
                [&json],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            ).unwrap();
            assert_eq!(count, 1);
            assert_eq!(content, text);
            assert_eq!(preview, format!("{}...", "a".repeat(100)));
            assert!(content.len() > preview.len());
            assert_eq!(favorite_type, "false");
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_search_history_body_fallback_and_favorite() {
        unsafe {
            for body in [None, Some(String::new())] {
                let handle = create_test_handle();
                assert!(!handle.is_null());
                let mut entry = ClipboardEntry::new_text("preview\n\t\"quoted\"\\", None);
                entry.body = body.clone();
                entry.is_favorite = true;
                (&*(handle as *mut CbnCore)).storage.add_clipboard_entry(&entry).unwrap();
                let query = CString::new("").unwrap();
                let json = take_string(cbn_search_history(handle, query.as_ptr(), 10));
                let parser = rusqlite::Connection::open_in_memory().unwrap();
                let (content, favorite_type): (String, String) = parser.query_row(
                    "SELECT json_extract(?1, '$[0].content'), json_type(?1, '$[0].isFavorite')",
                    [&json],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                ).unwrap();
                assert_eq!(content, body.as_deref().unwrap_or(&entry.preview));
                assert_eq!(favorite_type, "true");
                cbn_destroy(handle);
            }
        }
    }

    #[test]
    fn test_search_history_empty_results() {
        unsafe {
            let handle = create_test_handle();
            assert!(!handle.is_null());
            let query = CString::new("").unwrap();
            assert_eq!(take_string(cbn_search_history(handle, query.as_ptr(), 10)), "[]");
            let text = CString::new("existing text").unwrap();
            assert_eq!(cbn_add_clipboard_text(handle, text.as_ptr(), ptr::null()), CbnErrorCode::Success);
            let query = CString::new("no match").unwrap();
            assert_eq!(take_string(cbn_search_history(handle, query.as_ptr(), 10)), "[]");
            cbn_destroy(handle);
        }
    }

    #[test]
    fn test_create_note() {
        let handle = create_test_handle();
        assert!(!handle.is_null());
        
        let body = CString::new("Test note content").unwrap();
        let id_ptr = unsafe { cbn_create_note(handle, body.as_ptr()) };
        assert!(!id_ptr.is_null());
        
        unsafe { cbn_free_string(id_ptr) };
        unsafe { cbn_destroy(handle) };
    }
}

#[cfg(test)]
mod migration_tests {
    use super::*;
    use std::ffi::CString;
    struct Fixture(std::path::PathBuf);
    impl Fixture {
        fn new() -> Self {
            static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let path = std::env::temp_dir().join(format!("cbn-move-{}-{}-{}", std::process::id(),
                std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos(),
                NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)));
            std::fs::create_dir_all(path.join("目标 文件夹")).unwrap();
            Self(path)
        }
        fn default(&self) -> CString { CString::new(self.0.join("original/notes.db").to_str().unwrap()).unwrap() }
        fn target(&self) -> CString { CString::new(self.0.join("目标 文件夹").to_str().unwrap()).unwrap() }
    }
    impl Drop for Fixture { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

    #[test]
    fn migration_preserves_data_and_reopens_selected_location() { unsafe {
        let f = Fixture::new();
        let handle = cbn_init_managed(f.default().as_ptr());
        assert!(!handle.is_null());
        let storage = &(*(handle as *mut CbnCore)).storage;
        let note = Note::new("中文便签".into());
        storage.save_note(&note).unwrap();
        let mut entry = ClipboardEntry::new_text("favorite", None);
        entry.is_favorite = true;
        storage.add_clipboard_entry(&entry).unwrap();
        let image = CString::new("aW1hZ2U=").unwrap();
        assert_eq!(cbn_add_clipboard_image(handle, image.as_ptr()), CbnErrorCode::Success);
        let before = storage.get_visible_notes().unwrap();
        assert_eq!(cbn_move_storage(handle, f.target().as_ptr()), CbnErrorCode::Success);
        assert!(!f.0.join("original/notes.db").exists());
        assert_eq!(cbn_move_storage(handle, f.target().as_ptr()), CbnErrorCode::Success);
        cbn_destroy(handle);
        let reopened = cbn_init_managed(f.default().as_ptr());
        assert!(!reopened.is_null());
        let storage = &(*(reopened as *mut CbnCore)).storage;
        assert_eq!(storage.get_visible_notes().unwrap()[0].body, before[0].body);
        let connection = rusqlite::Connection::open(storage.path().unwrap()).unwrap();
        assert_eq!(connection.query_row("SELECT count(*) FROM clipboard_entries", [], |r| r.get::<_, i32>(0)).unwrap(), 2);
        assert_eq!(connection.query_row("SELECT is_favorite FROM clipboard_entries WHERE kind='text'", [], |r| r.get::<_, i32>(0)).unwrap(), 1);
        drop(connection);
        cbn_destroy(reopened);
        std::fs::rename(f.0.join("目标 文件夹"), f.0.join("disconnected")).unwrap();
        assert!(cbn_init_managed(f.default().as_ptr()).is_null());
        assert!(!f.0.join("original/notes.db").exists());
    } }

    #[test]
    fn migration_failures_keep_original_writable_and_do_not_overwrite() { unsafe {
        let f = Fixture::new();
        let handle = cbn_init_managed(f.default().as_ptr());
        assert!(!handle.is_null());
        let missing = CString::new(f.0.join("missing").to_str().unwrap()).unwrap();
        assert_eq!(cbn_move_storage(handle, missing.as_ptr()), CbnErrorCode::Database);
        let sidecar = f.0.join("目标 文件夹/notes.db-wal");
        std::fs::write(&sidecar, b"pending WAL").unwrap();
        assert_eq!(cbn_move_storage(handle, f.target().as_ptr()), CbnErrorCode::Database);
        std::fs::remove_file(sidecar).unwrap();
        let target = f.0.join("目标 文件夹/notes.db");
        std::fs::write(&target, b"existing data").unwrap();
        assert_eq!(cbn_move_storage(handle, f.target().as_ptr()), CbnErrorCode::Database);
        assert_eq!(std::fs::read(&target).unwrap(), b"existing data");
        std::fs::remove_file(&target).unwrap();
        // Force locator persistence to fail after the snapshot has been created.
        std::fs::create_dir(f.0.join("original/storage-location.sqlite")).unwrap();
        assert_eq!(cbn_move_storage(handle, f.target().as_ptr()), CbnErrorCode::Database);
        assert!(!target.exists());
        let body = CString::new("still writable").unwrap();
        let id = cbn_create_note(handle, body.as_ptr());
        assert!(!id.is_null());
        cbn_free_string(id);
        cbn_destroy(handle);
        let legacy = cbn_init(f.default().as_ptr());
        assert!(!legacy.is_null());
        assert_eq!((&*(legacy as *mut CbnCore)).storage.get_visible_notes().unwrap().len(), 1);
        cbn_destroy(legacy);
    } }
}
