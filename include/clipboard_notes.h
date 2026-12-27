//
//  clipboard_notes.h
//  ClipboardNotes
//
//  Shared C ABI declarations (C and C++)
//

#ifndef ClipboardNotes_Bridging_Header_h
#define ClipboardNotes_Bridging_Header_h

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - 错误码

typedef enum {
    CbnSuccess = 0,
    CbnInvalidArgument = 1,
    CbnDatabase = 2,
    CbnNotFound = 3,
    CbnQuotaExceeded = 4,
    CbnInternal = 5,
} CbnErrorCode;

// Offline OCR, top-left image pixels. One owner per page. Add UTF-8 fragments,
// then finish once. Optional grapheme stops use exclusive UTF-8 byte ends and
// absolute right edges. Inputs are copied, the image stays with the caller.
typedef struct { double x, y, width, height; } CbnOcrRect;
typedef struct { size_t end; double right; } CbnOcrStop;
typedef struct CbnOcrPage CbnOcrPage;
CbnOcrPage* cbn_ocr_new(void);
void cbn_ocr_add(CbnOcrPage*, const char* text, CbnOcrRect box, const CbnOcrStop* stops, size_t count);
void cbn_ocr_finish(CbnOcrPage*);
// Action 0 drag (inclusive), 1 whole fragment, 2 select all, 3 clear.
size_t cbn_ocr_select(CbnOcrPage*, double x, double y, double to_x, double to_y, uint32_t action);
// Borrowed until selection changes or page is released.
const CbnOcrRect* cbn_ocr_highlights(const CbnOcrPage*, size_t* count);
// Original reading order, with row breaks. NULL if empty. Release with cbn_free_string.
char* cbn_ocr_text(const CbnOcrPage*, int32_t selected);
void cbn_ocr_free(CbnOcrPage*);

// Vertically stitch tightly packed top-down BGRA8 frames (4 bytes per pixel).
// One owner per session. Calls on a session must be serialized.
// The first frame is copied. Returns NULL for invalid dimensions or buffers.
void* cbn_stitch_new(const uint8_t* bgra, size_t len, uint32_t width, uint32_t height);
// Appended rows, 0 for unchanged, -1 for unreliable alignment, -2 for size limit.
int32_t cbn_stitch_push(void* handle, const uint8_t* bgra, size_t len);
// Returns 1 when the last append was undone, otherwise 0.
int32_t cbn_stitch_undo(void* handle);
// Borrowed until the next mutation/free, width stays fixed.
const uint8_t* cbn_stitch_pixels(void* handle, uint32_t* height);
void cbn_stitch_free(void* handle);

// MARK: - 生命周期

/// 初始化核心
/// @param dbPath 数据库路径（UTF-8）
/// @return 核心实例句柄，失败返回 NULL
void* cbn_init(const char* dbPath);

/// Managed storage preserves the selected path across launches.
void* cbn_init_managed(const char* default_path);
/// Returned UTF-8 path must be freed with cbn_free_string.
char* cbn_storage_path(void* handle);
/// Move existing data to an existing directory, refusing occupied destinations.
CbnErrorCode cbn_move_storage(void* handle, const char* directory);


/// 销毁核心
/// @param handle 核心实例句柄
void cbn_destroy(void* handle);

// MARK: - 剪贴板

/// 添加剪贴板文本
/// @param handle 核心实例句柄
/// @param text 文本内容（UTF-8）
/// @param sourceApp 来源应用名称（可为 NULL）
/// @return 错误码
CbnErrorCode cbn_add_clipboard_text(void* handle, const char* text, const char* sourceApp);
CbnErrorCode cbn_add_clipboard_image(void* handle, const char* payload);

/// 按设置裁剪未收藏的剪贴板历史
CbnErrorCode cbn_trim_history(void* handle, int32_t limit);

// MARK: - 便签

/// 创建便签
/// @param handle 核心实例句柄
/// @param body 便签内容（UTF-8）
/// @return 便签 ID，需要调用 cbn_free_string 释放
char* cbn_create_note(void* handle, const char* body);

/// Save body/title/timestamp/revision only, preserving metadata and order.
/// id/body must be NUL-terminated UTF-8 without embedded NUL.
/// Returns CbnNotFound for a missing id.
CbnErrorCode cbn_save_note(void* handle, const char* id, const char* body);

/* Change only the note color (yellow, blue, green or pink) and revision. */
CbnErrorCode cbn_set_note_color(void* handle, const char* id, const char* color);

/// Move a visible note before a visible target; NULL before_id appends.
/// Returns CbnNotFound for missing or hidden IDs; moving before itself is a no-op.
CbnErrorCode cbn_move_note(void* handle, const char* id, const char* before_id);

/// 获取全部可见便签（按持久化顺序）
/// @param handle 核心实例句柄
/// @return JSON 字符串，需要调用 cbn_free_string 释放
char* cbn_get_notes(void* handle);

/// 删除便签
/// @param handle 核心实例句柄
/// @param id 便签 ID（UTF-8）
/// @return 错误码
CbnErrorCode cbn_delete_note(void* handle, const char* id);
CbnErrorCode cbn_delete_history_entry(void* handle, const char* id);

/// Persist favorite state (0 or 1); missing id returns CbnNotFound.
CbnErrorCode cbn_set_history_favorite(void* handle, const char* id, int32_t favorite);

// MARK: - 工具

/// 搜索历史
/// @param handle 核心实例句柄
/// @param query 搜索关键词（UTF-8）
/// @param limit 返回数量限制
/// @return JSON 字符串，需要调用 cbn_free_string 释放
char* cbn_search_history(void* handle, const char* query, int32_t limit);
/// Same JSON/ownership as history; filters favorites before applying limit.
char* cbn_search_favorites(void* handle, const char* query, int32_t limit);

/// 获取历史数量
/// @param handle 核心实例句柄
/// @return 历史记录数，失败返回 -1
int64_t cbn_get_history_count(void* handle);

/// 清空剪贴板历史（保留收藏）
/// @param handle 核心实例句柄
/// @return 错误码
CbnErrorCode cbn_clear_history(void* handle);

/// 释放字符串
/// @param ptr 需要释放的字符串指针
void cbn_free_string(char* ptr);

/// 获取版本号
/// @return 版本字符串（静态，无需释放）
const char* cbn_version(void);

typedef struct {
    const uint8_t* id;
    size_t id_len;
    const uint8_t* body;
    size_t body_len;
    double x, y, width, height;
    int32_t always_on_top;
    const uint8_t* color;
    size_t color_len;
} CbnNoteView;

// Callback fields are borrowed until return. Copy them; do not throw or destroy handle.
typedef void (*CbnNoteVisitor)(void* context, const CbnNoteView* note);
CbnErrorCode cbn_visit_notes(void* handle, CbnNoteVisitor visitor, void* context);
CbnErrorCode cbn_save_note_window(void* handle, const char* id,
    double x, double y, double width, double height, int32_t always_on_top);

typedef struct {
    const uint8_t* id; size_t id_len;
    const uint8_t* content; size_t content_len;
    const uint8_t* preview; size_t preview_len;
    const uint8_t* kind; size_t kind_len;
    int64_t timestamp;
    int32_t is_favorite;
} CbnHistoryView;
typedef void (*CbnHistoryVisitor)(void* context, const CbnHistoryView* entry);
CbnErrorCode cbn_visit_history(void* handle, const char* query, int32_t limit,
    CbnHistoryVisitor visitor, void* context);
// Main list only. The quick panel still uses cbn_visit_history for recent items of either kind.
CbnErrorCode cbn_visit_unstarred(void* handle, const char* query, int32_t limit,
    CbnHistoryVisitor visitor, void* context);
CbnErrorCode cbn_visit_favorites(void* handle, const char* query, int32_t limit,
    CbnHistoryVisitor visitor, void* context);

#ifdef __cplusplus
}
#endif
#endif /* ClipboardNotes_Bridging_Header_h */

