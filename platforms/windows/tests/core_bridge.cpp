#include "clipboard_notes.h"
#include <chrono>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

struct Snapshot {
    std::string id, body;
    double x, y, width, height;
    int top;
};
struct Visit {
    std::vector<Snapshot> notes;
    bool failed = false;
};
static void check(bool value) {
    if (!value)
        throw std::runtime_error("C ABI round-trip check failed");
}
static void collect(void *context, const CbnNoteView *view) noexcept {
    auto &result = *static_cast<Visit *>(context);
    try {
        check(std::string(reinterpret_cast<const char *>(view->color), view->color_len) == "yellow");
        result.notes.push_back({std::string(reinterpret_cast<const char *>(view->id), view->id_len),
                                std::string(reinterpret_cast<const char *>(view->body), view->body_len),
                                view->x, view->y, view->width, view->height, view->always_on_top});
    } catch (...) {
        result.failed = true;
    }
}
struct History {
    std::string id, body, preview, kind;
    int64_t timestamp;
    int32_t favorite;
};
struct HistoryVisit {
    std::vector<History> rows;
    bool failed = false;
};
static void history(void *context, const CbnHistoryView *row) noexcept {
    auto &output = *static_cast<HistoryVisit *>(context);
    try {
        auto str = [](const uint8_t *data, size_t len) {
            return std::string(reinterpret_cast<const char *>(data), len);
        };
        output.rows.push_back({str(row->id, row->id_len), str(row->content, row->content_len),
                               str(row->preview, row->preview_len), str(row->kind, row->kind_len),
                               row->timestamp, row->is_favorite});
    } catch (...) {
        output.failed = true;
    }
}
int main() {
    auto path = std::filesystem::temp_directory_path() /
                ("clipboard-notes-bridge-" +
                 std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".db");
    void *core = nullptr;
    int result = 0;
    try {
        core = cbn_init(path.u8string().c_str());
        check(core != nullptr);
        const std::string body = u8"中文😀\r\n第二行\t\"引用\"\\";
        char *raw = cbn_create_note(core, body.c_str());
        check(raw != nullptr);
        std::string id(raw);
        cbn_free_string(raw);
        check(cbn_save_note_window(core, id.c_str(), -1080, 42, 420, 360, 1) == CbnSuccess);
        cbn_destroy(core);
        core = nullptr;
        core = cbn_init(path.u8string().c_str());
        check(core != nullptr);
        Visit view;
        check(cbn_visit_notes(core, collect, &view) == CbnSuccess && !view.failed);
        check(view.notes.size() == 1);
        const auto &note = view.notes.front();
        check(note.id == id && note.body == body && note.x == -1080 && note.y == 42 && note.width == 420 &&
              note.height == 360 && note.top == 1);
        check(cbn_save_note(core, id.c_str(), "") == CbnSuccess);
        view.notes.clear();
        check(cbn_visit_notes(core, collect, &view) == CbnSuccess);
        check(view.notes.front().body.empty() && view.notes.front().top == 1);
        check(cbn_delete_note(core, id.c_str()) == CbnSuccess);
        view.notes.clear();
        check(cbn_visit_notes(core, collect, &view) == CbnSuccess && view.notes.empty());
        check(cbn_add_clipboard_text(core, body.c_str(), nullptr) == CbnSuccess);
        HistoryVisit captured;
        check(cbn_visit_history(core, u8"第二行", 50, history, &captured) == CbnSuccess && !captured.failed);
        check(captured.rows.size() == 1 && captured.rows.front().body == body);
        check(captured.rows.front().kind == "text" && captured.rows.front().timestamp > 0 &&
              captured.rows.front().favorite == 0);
        const auto textID = captured.rows.front().id;
        check(cbn_set_history_favorite(core, textID.c_str(), 1) == CbnSuccess);
        const std::string png =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=";
        check(cbn_add_clipboard_image(core, png.c_str()) == CbnSuccess);
        captured.rows.clear();
        check(cbn_visit_history(core, u8"图片", 50, history, &captured) == CbnSuccess && !captured.failed);
        check(captured.rows.size() == 1 && captured.rows.front().body == png &&
              captured.rows.front().kind == "image");
        const auto imageID = captured.rows.front().id;
        check(cbn_set_history_favorite(core, imageID.c_str(), 1) == CbnSuccess);
        check(cbn_add_clipboard_text(core, "ordinary newer history", nullptr) == CbnSuccess);
        captured.rows.clear();
        check(cbn_visit_unstarred(core, "", 50, history, &captured) == CbnSuccess && !captured.failed);
        check(captured.rows.size() == 1 && captured.rows.front().body == "ordinary newer history");
        captured.rows.clear();
        check(cbn_visit_favorites(core, u8"第二行", 1, history, &captured) == CbnSuccess && !captured.failed);
        check(captured.rows.size() == 1 && captured.rows.front().id == textID && captured.rows.front().favorite == 1);
        check(cbn_trim_history(core, 1) == CbnSuccess && cbn_clear_history(core) == CbnSuccess);
        cbn_destroy(core);
        core = cbn_init(path.u8string().c_str());
        check(core != nullptr && cbn_get_history_count(core) == 2);
        captured.rows.clear();
        check(cbn_visit_favorites(core, u8"图片", 50, history, &captured) == CbnSuccess && !captured.failed);
        check(captured.rows.size() == 1 && captured.rows.front().body == png && captured.rows.front().favorite == 1);
        check(cbn_set_history_favorite(core, textID.c_str(), 0) == CbnSuccess);
        check(cbn_clear_history(core) == CbnSuccess && cbn_get_history_count(core) == 1);
        check(cbn_set_history_favorite(core, "missing", 1) == CbnNotFound);
        check(cbn_set_history_favorite(core, imageID.c_str(), 2) == CbnInvalidArgument);
        check(cbn_visit_history(core, "", 5001, history, &captured) == CbnInvalidArgument);
        std::cout << "C++/Rust ABI, Unicode, persistence, favorites, geometry and delete checks passed\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        result = 1;
    }
    if (core)
        cbn_destroy(core);
    std::error_code ignored;
    std::filesystem::remove(path, ignored);
    std::filesystem::remove(path.string() + "-wal", ignored);
    std::filesystem::remove(path.string() + "-shm", ignored);
    return result;
}
