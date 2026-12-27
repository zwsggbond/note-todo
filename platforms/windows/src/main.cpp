#include "clipboard.h"
#include "clipboard_notes.h"
#include "capture.h"
#include "native_ui.h"
#include "settings.h"
#include "panel_delay.h"
#include "updater.h"
#include "reveal_geometry.h"
#include <cwctype>
#include <cerrno>
#include <cstdlib>
#include <filesystem>
#include <imm.h>
#include <iostream>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <sstream>

namespace {
constexpr UINT TrayMessage = WM_APP + 1, Rebuild = WM_APP + 2;
constexpr UINT_PTR HoverTimer = 1, FadeTimer = 2, CaptureTimer = 3, DeleteTimer = 4, VisualTimer = 5,
                   PasteTimer = 6, DragTimer = 7, UpdateTimer = 8;
std::filesystem::path executablePath() {
    std::vector<wchar_t> buffer(32768);
    DWORD size = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (!size || size >= buffer.size()) throw std::runtime_error("Executable path unavailable");
    return std::filesystem::path(std::wstring(buffer.data(), size));
}

std::filesystem::path defaultDatabasePath() {
    auto portable = executablePath().parent_path() / L"notes.db";
    auto hasData = [](const std::filesystem::path &path) {
        return std::filesystem::exists(path) ||
               std::filesystem::exists(path.parent_path() / L"storage-location.sqlite");
    };
    if (hasData(portable)) return portable;
    PWSTR folder = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &folder))) {
        auto legacy = std::filesystem::path(folder) / L"ClipboardNotes" / L"notes.db";
        CoTaskMemFree(folder);
        if (hasData(legacy) || std::filesystem::exists(executablePath().parent_path() / L"installed.flag")) return legacy;
    }
    return portable;
}

HRESULT createDesktopShortcut() {
    auto executable = executablePath();
    PWSTR desktop = nullptr;
    HRESULT result = SHGetKnownFolderPath(FOLDERID_Desktop, KF_FLAG_CREATE, nullptr, &desktop);
    if (FAILED(result)) return result;
    auto destination = std::filesystem::path(desktop) / L"note-todo.lnk";
    CoTaskMemFree(desktop);
    // Reserve the name without overwriting any existing shortcut or personal file.
    HANDLE reserved = CreateFileW(destination.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                  FILE_ATTRIBUTE_NORMAL, nullptr);
    if (reserved == INVALID_HANDLE_VALUE) return HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(reserved);
    IShellLinkW *link = nullptr;
    result = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&link));
    if (SUCCEEDED(result)) {
        result = link->SetPath(executable.c_str());
        if (SUCCEEDED(result)) result = link->SetWorkingDirectory(executable.parent_path().c_str());
        if (SUCCEEDED(result)) result = link->SetIconLocation(executable.c_str(), 0);
        if (SUCCEEDED(result)) {
            IPersistFile *file = nullptr;
            result = link->QueryInterface(IID_PPV_ARGS(&file));
            if (SUCCEEDED(result)) {
                result = file->Save(destination.c_str(), TRUE);
                file->Release();
            }
        }
        link->Release();
    }
    if (FAILED(result)) DeleteFileW(destination.c_str());
    return result;
}

struct Entry {
    std::string id, kind = "text", color = "yellow";
    // A card and its model own one immutable payload, even for large PNGs.
    std::shared_ptr<const std::string> payload;
    const std::string &body() const { return *payload; }
    std::wstring preview;
    int64_t timestamp = 0;
    bool history = false, favorite = false;
};
// Horizontal edges use the inner settings width, between the 16-DIP margins.
struct SettingsEdge {
    int offset, numerator, denominator;
    SettingsEdge(int offset, int numerator = 0, int denominator = 1)
        : offset(offset), numerator(numerator), denominator(denominator) {}
    int resolve(int innerWidth) const { return offset + innerWidth * numerator / denominator; }
};
struct SettingsPosition {
    HWND control;
    SettingsEdge left, right;
    int top, height;
};
struct Card;
struct App {
    void *core = nullptr;
    Settings settings;
    screen::Studio shots;
    HWND camera = nullptr;
    HWND window = nullptr, view = nullptr, search = nullptr, editor = nullptr, add = nullptr, save = nullptr,
         cancel = nullptr, gear = nullptr, pin = nullptr, notesTab = nullptr, historyTab = nullptr, shortcutHint = nullptr;
    HWND quick = nullptr, quickSearch = nullptr, quickList = nullptr, quickPaste = nullptr,
         quickExpand = nullptr, quickEmpty = nullptr, quickStatus = nullptr, previous = nullptr;
    int quickPressedRow = LB_ERR;
    HWND settingsView = nullptr, back = nullptr;
    HWND allHistory = nullptr, favoriteHistory = nullptr;
    HWND noteMeasure = nullptr, emptyAction = nullptr;
    int requestedTextHeight = 0;
    SIZE sizeBeforePin{};
    UINT dpiBeforePin = 96;
    bool favoritesOnly = false;
    std::vector<HWND> settingsControls;
    std::vector<HWND> settingsFields;
    std::vector<SettingsPosition> settingsPositions;
    std::vector<std::pair<int, int>> settingsGroups;
    std::vector<HWND> clipboardControls, edgeControls, hideDelayControls;
    std::map<HWND, std::function<void()>> changes;
    std::map<HWND, std::function<void(int)>> spinChanges;
    using ShortcutSlot = int;
    static constexpr int QuickKey = capture_keys::Quick, ScreenshotKey = capture_keys::Screenshot,
                         TextKey = capture_keys::TextCapture;
    struct Hotkey {
        UINT id = 0, key = 0, modifiers = 0;
        HWND recorder = nullptr;
        Settings::Shortcut pending{'V'};
    };
    Hotkey shortcuts[capture_keys::Count];
    Hotkey *recording = nullptr;
    int settingsCategory = 0, settingsScroll = 0, settingsTotal = 0;
    std::vector<Entry> entries, quickEntries;
    std::vector<std::unique_ptr<Card>> cards;
    struct HistorySnapshot {
        std::vector<Entry> entries;
        std::vector<std::unique_ptr<Card>> cards;
        std::string query;
        bool valid = false;
    };
    HistorySnapshot historyCache[2];
    bool loadedEntries = false, loadedHistory = false, loadedFavorites = false;
    std::string loadedQuery;
    bool history = false, inSettings = false, editing = false, adding = false, hoverOpened = false,
         closing = false, clipboardListening = false;
    bool restoring = false, testing = false, updateUIActive = false, pinned = false;
    update_lifecycle::State updateLifecycle;
    std::string editingID, armedID;
    std::wstring original, status = L"就绪";
    int scroll = 0, total = 0, alpha = 255, targetAlpha = 255;
    ULONGLONG fadeStarted = 0, hoverStarted = 0, exitStarted = 0, deleteDeadline = 0;
    int fadeFrom = 255;
    HMONITOR hoverMonitor = nullptr;
    HMONITOR fixedMonitor = nullptr;
    UINT taskbarCreated = 0;
    NOTIFYICONDATAW tray{};
    DWORD seenSequence = 0;
    int captureRetries = 0, pasteRetries = 0;
    std::string draggingID;
    int dropIndex = -1;
    POINT dragStart{};
    bool dragging = false, trackingCardMenu = false;
    ~App();
    void create();
    void layout();
    void resizePanel(bool useSettings = false);
    int presentedHeight() const {
        return inSettings && !pinned && settings.width == visual::panelWidth && settings.height == visual::panelHeight
            ? 730 : settings.height;
    }
    void leaveSettings() {
        const int previousHeight = presentedHeight();
        inSettings = false;
        if (presentedHeight() != previousHeight) resizePanel();
    }
    void fitPanelSize(int width, int height, bool alignToAnchor);
    void paint();
    bool loadEntries(bool useCache = false);
    void invalidateHistoryCache();
    void rebuildCards();
    void layoutCards();
    void setStatus(const std::wstring &);
    void beginEdit(const Entry *entry = nullptr);
    bool saveEdit();
    void cancelEdit();
    bool dirty() const;
    bool confirmQuit();
    void erase(const Entry &);
    void copy(const Entry &);
    void toggleFavorite(const Entry &);
    void moveNote(const std::string &, const char *);
    void stepNote(const std::string &, int);
    void show(bool top = false, bool activate = true);
    void applyPanelLevel();
    void setPinned(bool);
    bool allowsAutomaticHide() const {
        return !trackingCardMenu && !pinned && !settings.fixedDisplay() && hoverOpened && settings.autoHide;
    }
    void hide();
    void fade(bool);
    void tickFade();
    void hover();
    void applyTheme();
    void optionsChanged();
    void setHistory(bool);
    void openSettings();
    void buildSettings();
    void layoutSettings();
    void refreshSettingsAvailability();
    void saveSettings();
    bool commitSettingsEnter(const MSG &, bool imeComposing, bool ctrlDown, bool altDown);
    bool registerShortcut(ShortcutSlot, Settings::Shortcut);
    void stopRecording(UINT key = 0, UINT modifiers = 0);
    void screenshot(screen::Mode);
    void captureCommand(int slot);
    bool recognitionDraft(const std::wstring &);
    bool collects() const { return settings.clipboard && !settings.paused; }
    bool skipSequence(DWORD sequence) const {
        return sequence == seenSequence || sequence == clipboard::ownSequence;
    }
    bool storeClipboard(const std::string &, bool, DWORD);
    void recordCopy(HWND, const std::string &, bool);
    void startClipboard();
    void capture();
    void createQuick();
    void openQuick();
    void loadQuick(bool preserveSelection = true);
    void layoutQuick();
    void pasteQuick(bool);
    void returnToPrevious();
    void menu();
    void paintSettings();
    void drawQuick(DRAWITEMSTRUCT *);
};
App *app = nullptr;
std::wstring trim(std::wstring value) {
    auto blank = [](wchar_t c) { return iswspace(c) != 0; };
    while (!value.empty() && blank(value.back()))
        value.pop_back();
    size_t start = 0;
    while (start < value.size() && blank(value[start]))
        ++start;
    return value.substr(start);
}
std::wstring lower(std::wstring value) {
    for (auto &c : value)
        c = static_cast<wchar_t>(towlower(c));
    return value;
}
bool composing(HWND window) {
    HIMC context = ImmGetContext(window);
    if (!context)
        return false;
    bool marked = ImmGetCompositionStringW(context, GCS_COMPSTR, nullptr, 0) > 0;
    ImmReleaseContext(window, context);
    return marked;
}
MONITORINFO monitorAt(POINT point) {
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    GetMonitorInfoW(MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST), &info);
    return info;
}
std::wstring timestampText(int64_t milliseconds) {
    if (milliseconds <= 0)
        return {};
    ULARGE_INTEGER ticks{};
    ticks.QuadPart = (static_cast<ULONGLONG>(milliseconds) + 11644473600000ULL) * 10000;
    FILETIME utc{ticks.LowPart, ticks.HighPart}, local{};
    SYSTEMTIME time{};
    if (!FileTimeToLocalFileTime(&utc, &local) || !FileTimeToSystemTime(&local, &time))
        return {};
    wchar_t value[32]{};
    swprintf(value, 32, L"%02u-%02u %02u:%02u", time.wMonth, time.wDay, time.wHour, time.wMinute);
    return value;
}
using capture_keys::shortcutName;
void visitNote(void *context, const CbnNoteView *note) noexcept {
    auto *result = static_cast<std::pair<std::vector<Entry> *, bool> *>(context);
    try {
        Entry e;
        e.id.assign(reinterpret_cast<const char *>(note->id), note->id_len);
        e.payload = std::make_shared<const std::string>(reinterpret_cast<const char *>(note->body), note->body_len);
        e.color.assign(reinterpret_cast<const char *>(note->color), note->color_len);
        result->first->push_back(std::move(e));
    } catch (...) {
        result->second = false;
    }
}
void visitHistory(void *context, const CbnHistoryView *row) noexcept {
    auto *result = static_cast<std::pair<std::vector<Entry> *, bool> *>(context);
    try {
        Entry e;
        e.id.assign(reinterpret_cast<const char *>(row->id), row->id_len);
        e.payload = std::make_shared<const std::string>(reinterpret_cast<const char *>(row->content), row->content_len);
        e.kind.assign(reinterpret_cast<const char *>(row->kind), row->kind_len);
        e.preview = ui::wide(std::string(reinterpret_cast<const char *>(row->preview), row->preview_len));
        e.timestamp = row->timestamp;
        e.favorite = row->is_favorite != 0;
        e.history = true;
        result->first->push_back(std::move(e));
    } catch (...) {
        result->second = false;
    }
}
LRESULT CALLBACK mainProc(HWND, UINT, WPARAM, LPARAM);
LRESULT CALLBACK viewProc(HWND, UINT, WPARAM, LPARAM);
LRESULT CALLBACK cardProc(HWND, UINT, WPARAM, LPARAM);
LRESULT CALLBACK settingsProc(HWND, UINT, WPARAM, LPARAM);
LRESULT CALLBACK quickProc(HWND, UINT, WPARAM, LPARAM);
LRESULT CALLBACK quickListProc(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);
LRESULT CALLBACK gripProc(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);

struct Paper {
    const char *key;
    const wchar_t *name;
    uint32_t tint;
};
constexpr Paper papers[] = {{"yellow", L"黄色", 0xFFAD21}, {"blue", L"蓝色", 0x4397FF},
                            {"green", L"绿色", 0x33BD8E}, {"pink", L"粉色", 0xFA7594}};

struct Card {
    static constexpr int textLeft = visual::pageInset, textInset = 2 * textLeft, padding = 52;
    Entry entry;
    HWND window = nullptr, body = nullptr, copyButton = nullptr, deleteButton = nullptr,
         grip = nullptr, colorButton = nullptr, editButton = nullptr, favoriteButton = nullptr, ocrButton = nullptr;
    std::unique_ptr<Gdiplus::Bitmap> image;
    bool hovered = false;
    int height = 80, y = 0, measuredWidth = 0, measuredHeight = 24;
    UINT measuredDpi = 0;
    explicit Card(const Entry &e) : entry(e) {}
    void realize() {
        if (window)
            return;
        window = CreateWindowExW(WS_EX_CONTROLPARENT, L"ClipboardNotes.Card", L"便签卡片",
                                 WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 0, 0, 1, 1, app->view, nullptr,
                                 ui::instance, this);
        if (!window)
            throw std::runtime_error("Cannot create card");
    }
    ~Card() {
        if (window)
            DestroyWindow(window);
    }
    uint32_t paperTint() const {
        for (const auto &paper : papers)
            if (entry.color == paper.key)
                return paper.tint;
        return ui::palette().accent;
    }
    void applyColor(const Paper &paper) {
        if (entry.color == paper.key)
            return;
        if (cbn_set_note_color(app->core, entry.id.c_str(), paper.key) != CbnSuccess) {
            app->setStatus(L"颜色保存失败，已保留原色");
            return;
        }
        entry.color = paper.key;
        for (auto &item : app->entries)
            if (item.id == entry.id)
                item.color = paper.key;
        SetPropW(window, L"NoteTint", reinterpret_cast<HANDLE>(static_cast<UINT_PTR>(paper.tint)));
        SendMessageW(body, EM_SETBKGNDCOLOR, 0, ui::rgb(ui::cardBackground(window)));
        RedrawWindow(window, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    }
    void create() {
        hovered = false;
        copyButton = ui::button(window, L"复制全文", [this] { app->copy(entry); }, ui::Icon::Copy);
        deleteButton = ui::button(window, entry.history ? L"删除" : L"删除便签", [this] { app->erase(entry); }, ui::Icon::Trash);
        if (entry.history) {
            favoriteButton = ui::button(window, entry.favorite ? L"取消收藏" : L"收藏，清理历史时保留",
                                        [this] { app->toggleFavorite(entry); },
                                        entry.favorite ? ui::Icon::Starred : ui::Icon::Star);
            ui::buttons[favoriteButton].selected = entry.favorite;
            if (entry.kind == "image")
                ocrButton = ui::button(window, L"提取文字", [this] { app->shots.ocr.history(entry.payload); });
        } else {
            SetPropW(window, L"NoteTint", reinterpret_cast<HANDLE>(static_cast<UINT_PTR>(paperTint())));
            colorButton = ui::button(window, L"便签颜色", [this] {
                SendMessageW(window, WM_CONTEXTMENU, reinterpret_cast<WPARAM>(colorButton), -1);
            }, ui::Icon::Palette);
            editButton = ui::button(window, L"编辑便签", [this] { app->beginEdit(&entry); }, ui::Icon::Edit);
            grip = ui::button(window, L"拖动排序，Alt+方向键调整顺序", [] {}, ui::Icon::Grip);
            SetWindowSubclass(grip, gripProc, 2, reinterpret_cast<DWORD_PTR>(this));
        }
        ui::buttons[deleteButton].danger = app->armedID == entry.id;
        if (entry.kind == "image")
            image = clipboard::bitmap(entry.body());
        else {
            body = ui::edit(window, true, true, entry.history);
            if (entry.history) {
                SetWindowTextW(body, ui::wide(entry.body()).c_str());
                ui::styleEdit(body);
            } else
                ui::setNoteText(body, ui::wide(entry.body()));
        }
    }
    int measure(int width) {
        if (entry.kind == "image" || (entry.history && entry.body().size() > 4000))
            return 180;
        const UINT dpi = GetDpiForWindow(app->view);
        if (measuredWidth == width && measuredDpi == dpi)
            return measuredHeight;
        measuredWidth = width;
        measuredDpi = dpi;
        if (!entry.history) {
            // Share one hidden RichEdit to measure the same wrapping, paragraph spacing and DPI
            // as the visible body, without realizing every offscreen note.
            MoveWindow(app->noteMeasure, 0, 0, ui::px(app->view, width - textInset), ui::px(app->view, 24), FALSE);
            ui::setNoteText(app->noteMeasure, ui::wide(entry.body()));
            app->requestedTextHeight = 0;
            SendMessageW(app->noteMeasure, EM_REQUESTRESIZE, 0, 0);
            measuredHeight = std::max(24, MulDiv(app->requestedTextHeight, 96, dpi) + 6);
            return measuredHeight;
        }
        HWND target = app->view;
        HDC dc = GetDC(target);
        auto old = SelectObject(dc, ui::font(target, 14));
        RECT r{0, 0, ui::px(target, std::max(30, width - textInset)), 0};
        auto text = ui::wide(entry.body());
        DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r,
                  DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
        SelectObject(dc, old);
        ReleaseDC(target, dc);
        measuredHeight = std::clamp(MulDiv(r.bottom, 96, GetDpiForWindow(target)) + 6, 24, 180);
        return measuredHeight;
    }
    void layout(int width) {
        const int row = height - 35;
        ui::move(deleteButton, width - 38, row, 30, 30);
        if (entry.history) {
            if (ocrButton) ui::move(ocrButton, width - 178, row, 68, 30);
            ui::move(favoriteButton, width - 106, row, 30, 30);
            ui::move(copyButton, width - 72, row, 30, 30);
        } else {
            ui::move(grip, 7, row, 30, 30);
            ui::move(colorButton, 41, row, 30, 30);
            ui::move(copyButton, width - 106, row, 30, 30);
            ui::move(editButton, width - 72, row, 30, 30);
            EnableWindow(grip, trim(ui::text(app->search)).empty());
        }
        // ui::move sends WM_SETFONT and would replace the measured character formatting.
        if (body)
            MoveWindow(body, ui::px(window, textLeft), ui::px(window, 12), ui::px(window, width - textInset),
                       ui::px(window, height - padding), TRUE);
    }
    void paint() {
        ui::Paint p(window);
        const auto &palette = ui::palette();
        ui::panelBackground(p.dc, window, p.bounds, palette.background);
        {
            Gdiplus::Graphics g(p.dc);
            g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
            float scale = GetDpiForWindow(window) / 96.f;
            ui::round(g, {.5f, .5f, p.bounds.right - 1.f, p.bounds.bottom - 1.f}, visual::cardRadius * scale,
                      ui::cardBackground(window), palette.border, scale * .5f);
            if (image) {
                float maxW = p.bounds.right - textInset * scale, maxH = p.bounds.bottom - padding * scale;
                float factor = std::min(maxW / image->GetWidth(), maxH / image->GetHeight());
                g.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
                g.DrawImage(image.get(), textLeft * scale, 12 * scale, image->GetWidth() * factor,
                            image->GetHeight() * factor);
            }
        }
        int width = MulDiv(p.bounds.right, 96, GetDpiForWindow(window));
        if (entry.history && app->armedID == entry.id) {
            ui::label(p.dc, window, L"再点删除", ui::rect(window, width - (ocrButton ? 246 : 174), height - 31, 62, 22),
                      11, ui::dangerColor());
        } else if (entry.history) {
            const auto kind = entry.kind == "image" ? L"图片" : L"文本";
            const auto label = std::wstring(entry.favorite ? L"已收藏 · " : L"") + kind + L" · " + timestampText(entry.timestamp);
            ui::label(p.dc, window, label, ui::rect(window, textLeft, height - 31, width - (ocrButton ? 200 : 128), 22), 11, ui::secondary());
        }
    }
};

App::~App() {
    updates::stop();
    shots.shutdown();
    cards.clear();
    if (window && IsWindow(window))
        DestroyWindow(window);
    if (quick && IsWindow(quick))
        DestroyWindow(quick);
    if (core)
        cbn_destroy(core);
}
void App::setStatus(const std::wstring &text) {
    status = text;
    InvalidateRect(window, nullptr, FALSE);
}
void App::create() {
    ui::registerClass(L"ClipboardNotes.Panel", mainProc);
    ui::registerClass(L"ClipboardNotes.List", viewProc);
    ui::registerClass(L"ClipboardNotes.Card", cardProc);
    ui::registerClass(L"ClipboardNotes.Settings", settingsProc);
    ui::registerClass(L"ClipboardNotes.Quick", quickProc);
    window = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_LAYERED | WS_EX_CONTROLPARENT,
                             L"ClipboardNotes.Panel", L"便签与剪贴板", WS_POPUP | WS_CLIPCHILDREN, 0, 0,
                             settings.width, settings.height, nullptr, nullptr, ui::instance, nullptr);
    if (!window)
        throw std::runtime_error("Cannot create panel");
    shots.pins.keys = &settings.bindings;
    shots.init(window, [this](const std::wstring &text) { return recognitionDraft(text); });
    // Let the edit control and the IME receive even globally registered letters.
    shots.editingText = [this](bool editing) {
        for (int i = QuickKey; i < capture_keys::Area; ++i) {
            auto &key = shortcuts[i];
            if (!key.id) continue;
            if (editing) UnregisterHotKey(window, key.id);
            else if (!RegisterHotKey(window, key.id, key.modifiers | MOD_NOREPEAT, key.key)) {
                key.id = 0;
                setStatus(L"快捷键恢复失败，请在设置中重新应用");
            }
        }
    };
    shots.pins.copyImage = [this](HWND owner, const screen::Frame &frame) {
        std::string png;
        if (!clipboard::writePixels(owner, frame.pixels(), frame.w, frame.h, collects() ? &png : nullptr))
            return false;
        if (!png.empty()) recordCopy(owner, png, true);
        return true;
    };
    shots.ocr.copyText = [this](HWND owner, const std::wstring &text) {
        auto bytes = ui::utf8(text);
        if (!clipboard::write(owner, bytes, false)) return false;
        recordCopy(owner, bytes, false);
        return true;
    };
    search = ui::control(window, L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL);
    SendMessageW(search, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"搜索便签…"));
    notesTab = ui::button(window, L"便签", [this] { setHistory(false); });
    historyTab = ui::button(window, L"剪贴板", [this] { setHistory(true); });
    auto setScope = [this](bool favorite) {
        if (favoritesOnly == favorite && loadedHistory) return;
        const bool previousScope = favoritesOnly;
        favoritesOnly = favorite;
        if (!loadEntries(true))
            favoritesOnly = previousScope;
        layout();
    };
    allHistory = ui::button(window, L"全部", [setScope] { setScope(false); });
    favoriteHistory = ui::button(window, L"收藏", [setScope] { setScope(true); });
    camera = ui::button(window, L"截图，可复制、保存、贴图、提取文字或滚动截图",
                        [this] { screenshot(screen::Mode::Area); }, ui::Icon::Capture);
    gear = ui::button(window, L"设置", [this] { openSettings(); }, ui::Icon::Gear);
    pin = ui::button(window, L"固定面板，鼠标离开不收起；拖动顶部移动，拖动边缘调整大小", [this] { setPinned(!pinned); }, ui::Icon::Pin);
    add = ui::button(window, L"新增便签", [this] { beginEdit(); }, ui::Icon::Plus, true);
    save = ui::button(window, L"保存", [this] { saveEdit(); }, ui::Icon::None, true);
    cancel = ui::button(window, L"取消", [this] { cancelEdit(); });
    editor = ui::edit(window, true);
    ui::styleEdit(editor);
    shortcutHint = ui::button(window, shortcutName(settings.key, settings.modifiers).c_str(), [this] {
        settingsCategory = 1;
        openSettings();
    });
    view = CreateWindowExW(WS_EX_CONTROLPARENT, L"ClipboardNotes.List", L"便签列表",
                           WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_VSCROLL, 0, 0, 1, 1, window, nullptr,
                           ui::instance, nullptr);
    settingsView = CreateWindowExW(WS_EX_CONTROLPARENT, L"ClipboardNotes.Settings", L"设置",
                                   WS_CHILD | WS_CLIPCHILDREN | WS_VSCROLL, 0, 0, 1, 1, window, nullptr,
                                   ui::instance, nullptr);
    if (!view || !settingsView)
        throw std::runtime_error("Cannot create containers");
    emptyAction = ui::button(window, L"新建便签", [this] {
        if (trim(ui::text(search)).empty())
            beginEdit();
        else {
            SetWindowTextW(search, L"");
            SetFocus(search);
        }
    });
    noteMeasure = ui::edit(view, true, true, false);
    ShowWindow(noteMeasure, SW_HIDE);
    SendMessageW(noteMeasure, EM_SETEVENTMASK, 0, ENM_REQUESTRESIZE);
    for (HWND tab : {notesTab, historyTab, allHistory, favoriteHistory})
        ui::buttons[tab].navigation = true;
    ui::buttons[shortcutHint].link = true;
    SetLayeredWindowAttributes(window, 0, 255, LWA_ALPHA);
    tray.cbSize = sizeof(tray);
    tray.hWnd = window;
    tray.uID = 1;
    tray.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    tray.uCallbackMessage = TrayMessage;
    tray.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    lstrcpyW(tray.szTip, L"剪贴板与便签 · 左键显示/隐藏 · 右键打开菜单");
    if (!testing && !Shell_NotifyIconW(NIM_ADD, &tray))
        throw std::runtime_error("Cannot create tray icon");
    taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
    // optionsChanged owns listener, shortcut, layout and theme initialization.
    optionsChanged();
    if (settings.fixedDisplay())
        show(false, false);
}
void App::layout() {
    if (!search)
        return;
    RECT r;
    GetClientRect(window, &r);
    int w = MulDiv(r.right, 96, GetDpiForWindow(window)), h = MulDiv(r.bottom, 96, GetDpiForWindow(window));
    ui::shape(window, visual::panelRadius);
    ui::move(notesTab, 16, 14, 78, 32);
    ui::move(historyTab, 96, 14, 90, 32);
    ui::move(camera, w - 122, 14, 32, 32);
    ui::move(pin, w - 84, 14, 32, 32);
    ui::move(gear, w - 46, 14, 32, 32);
    ui::move(search, 44, 69, w - 72 - (history ? 124 : 86), 20);
    ui::move(add, w - 92, 62, 76, 34);
    ui::move(allHistory, w - 130, 64, 56, 30);
    ui::move(favoriteHistory, w - 72, 64, 56, 30);
    const int editorBottom = std::min(220, h - 50);
    if (editing) {
        ui::move(editor, 24, 64, w - 48, editorBottom - 106);
        ui::move(cancel, w - 146, editorBottom - 32, 60, 26);
        ui::move(save, w - 80, editorBottom - 32, 56, 26);
    }
    int top = !history && editing ? editorBottom + 10 : 102;
    ui::move(view, 14, top, w - 28, std::max(20, h - top - 42));
    ui::move(settingsView, 0, 2, w, h - 43);
    ui::move(shortcutHint, w - 148, h - 32, 134, 24);
    ShowWindow(notesTab, !inSettings && settings.clipboard ? SW_SHOW : SW_HIDE);
    for (HWND control : {gear, pin, camera})
        ShowWindow(control, inSettings ? SW_HIDE : SW_SHOW);
    ShowWindow(search, !inSettings && (history || !editing) ? SW_SHOW : SW_HIDE);
    ShowWindow(historyTab, !inSettings && settings.clipboard ? SW_SHOW : SW_HIDE);
    for (HWND control : {allHistory, favoriteHistory})
        ShowWindow(control, !inSettings && history ? SW_SHOW : SW_HIDE);
    ui::setSelected(allHistory, !favoritesOnly);
    ui::setSelected(favoriteHistory, favoritesOnly);
    ShowWindow(view, inSettings || (editing && !history && h - top < 68) ? SW_HIDE : SW_SHOW);
    ShowWindow(settingsView, inSettings ? SW_SHOW : SW_HIDE);
    ShowWindow(add, !inSettings && !history && !editing ? SW_SHOW : SW_HIDE);
    for (HWND control : {editor, save, cancel})
        ShowWindow(control, !inSettings && !history && editing ? SW_SHOW : SW_HIDE);
    ShowWindow(shortcutHint, settings.clipboard && !inSettings ? SW_SHOW : SW_HIDE);
    ui::setSelected(notesTab, !history);
    ui::setSelected(historyTab, history);
    layoutCards();
    if (inSettings)
        layoutSettings();
    InvalidateRect(window, nullptr, FALSE);
}
void App::paint() {
    ui::Paint p(window);
    auto &c = ui::palette();
    ui::panelBackground(p.dc, window, p.bounds, c.background);
    int w = MulDiv(p.bounds.right, 96, GetDpiForWindow(window)),
        h = MulDiv(p.bounds.bottom, 96, GetDpiForWindow(window));
    {
        Gdiplus::Graphics g(p.dc);
        g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
        float scale = GetDpiForWindow(window) / 96.f;
        ui::round(g, {.5f, .5f, p.bounds.right - 1.f, p.bounds.bottom - 1.f}, visual::panelRadius * scale,
                  c.background, c.border, scale, !ui::skyEnabled());
        if (!inSettings && (!editing || history)) {
            const bool focused = GetFocus() == search;
            ui::round(g, {16 * scale, 62 * scale, (w - 32 - (history ? 124 : 86)) * scale, 34 * scale}, 17 * scale, c.elevated,
                      focused ? c.accent : c.border, focused ? 2 * scale : scale);
            ui::icon(g, ui::Icon::Search, 25 * scale, 72 * scale, 14 * scale, ui::secondary());
        }
        if (!inSettings && editing && !history)
            ui::round(g, {16 * scale, 56 * scale, (w - 32) * scale, (std::min(220, h - 50) - 56) * scale},
                      visual::cardRadius * scale, c.elevated, c.accent, scale);
    }
    if (!inSettings) {
        if (!history) {
            if (!settings.clipboard)
                ui::label(p.dc, window, L"便签", ui::rect(window, 16, 10, 90, 34), 20, ui::textColor(),
                          DT_LEFT | DT_VCENTER | DT_SINGLELINE, true);
            if (editing)
                ui::label(p.dc, window,
                          adding ? L"新建便签 · Ctrl+Enter 保存" : L"编辑便签 · Ctrl+Enter 保存",
                          ui::rect(window, 24, std::min(220, h - 50) - 30, std::max(20, w - 178), 20), 11,
                          ui::secondary());
        }
    }
    const bool confirming = !history && !inSettings && !armedID.empty();
    ui::label(p.dc, window, confirming ? L"再点垃圾桶确认删除" : status, ui::rect(window, 16, h - 36, w - (settings.clipboard && !inSettings ? 172 : 32), 32), 12,
              ui::secondary());
}
void App::invalidateHistoryCache() {
    for (auto &snapshot : historyCache) {
        snapshot.valid = false;
        snapshot.cards.clear();
        snapshot.entries.clear();
    }
    loadedHistory = false;
}
bool App::loadEntries(bool useCache) {
    const auto query = history ? ui::utf8(ui::text(search)) : std::string();
    if (!useCache) invalidateHistoryCache();
    if (useCache && history && loadedHistory && loadedFavorites == favoritesOnly && loadedQuery == query)
        return true;
    auto &cached = historyCache[favoritesOnly ? 1 : 0];
    const bool restore = useCache && history && cached.valid && cached.query == query;
    std::vector<Entry> loaded;
    std::vector<std::unique_ptr<Card>> restoredCards;
    if (restore) {
        loaded = std::move(cached.entries);
        restoredCards = std::move(cached.cards);
        cached.valid = false;
    } else {
        std::pair<std::vector<Entry> *, bool> context{&loaded, true};
        CbnErrorCode result;
        if (history)
            result = favoritesOnly ? cbn_visit_favorites(core, query.c_str(), 5000, visitHistory, &context)
                                   : cbn_visit_unstarred(core, query.c_str(), 5000, visitHistory, &context);
        else
            result = cbn_visit_notes(core, visitNote, &context);
        if (result != CbnSuccess || !context.second) {
            setStatus(L"读取失败，现有列表已保留，请重试");
            return false;
        }
    }
    if (useCache && history && loadedHistory && loadedFavorites != favoritesOnly) {
        auto &previous = historyCache[loadedFavorites ? 1 : 0];
        // Keep measurements and models, but release offscreen native controls and bitmaps.
        for (auto &card : cards) {
            if (card->window) DestroyWindow(card->window);
            card->image.reset();
        }
        previous.entries = std::move(entries);
        previous.cards = std::move(cards);
        previous.query = loadedQuery;
        previous.valid = true;
    }
    loadedEntries = true;
    entries = std::move(loaded);
    loadedHistory = history;
    loadedFavorites = favoritesOnly;
    loadedQuery = query;
    if (restore) {
        cards = std::move(restoredCards);
        scroll = 0;
        layoutCards();
        InvalidateRect(view, nullptr, FALSE);
    } else {
        rebuildCards();
    }
    if (history)
        setStatus(std::to_wstring(entries.size()) + (favoritesOnly ? L" 条收藏" : L" 条剪贴板记录"));
    return true;
}
void App::rebuildCards() {
    // Keep unchanged controls and their width/DPI measurements across searches and refreshes.
    std::map<std::string, std::unique_ptr<Card>> previous;
    for (auto &card : cards) previous.emplace(card->entry.id, std::move(card));
    cards.clear();
    auto query = lower(trim(ui::text(search)));
    for (const auto &entry : entries) {
        if (!history && !query.empty() && lower(ui::wide(entry.body())).find(query) == std::wstring::npos)
            continue;
        auto found = previous.find(entry.id);
        if (found != previous.end() && found->second->entry.body() == entry.body() &&
            found->second->entry.kind == entry.kind && found->second->entry.color == entry.color &&
            found->second->entry.preview == entry.preview && found->second->entry.timestamp == entry.timestamp &&
            found->second->entry.favorite == entry.favorite && found->second->entry.history == entry.history) {
            found->second->entry.payload = entry.payload;
            cards.push_back(std::move(found->second));
        } else
            cards.push_back(std::make_unique<Card>(entry));
        if (cards.back()->window) {
            ui::buttons[cards.back()->deleteButton].danger = armedID == entry.id;
            InvalidateRect(cards.back()->deleteButton, nullptr, FALSE);
        }
    }
    previous.clear();
    if (!history)
        setStatus(query.empty() ? std::to_wstring(cards.size()) + L" 条便签"
                                : L"找到 " + std::to_wstring(cards.size()) + L" 条 · 搜索时暂停排序");
    scroll = 0;
    layoutCards();
    InvalidateRect(view, nullptr, FALSE);
}
void App::layoutCards() {
    if (!view)
        return;
    RECT r;
    GetClientRect(view, &r);
    int w = MulDiv(r.right, 96, GetDpiForWindow(view)), h = MulDiv(r.bottom, 96, GetDpiForWindow(view));
    const bool showEmptyAction = !inSettings && cards.empty() &&
                                 (history ? !trim(ui::text(search)).empty() : !editing);
    if (showEmptyAction) {
        SetWindowTextW(emptyAction, trim(ui::text(search)).empty() ? L"新建便签" : L"清空搜索");
        ui::move(emptyAction, 14 + w / 2 - 54, 102 + h / 2 - 1, 108, 30);
        SetWindowPos(emptyAction, HWND_TOP, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
    }
    ShowWindow(emptyAction, showEmptyAction ? SW_SHOWNA : SW_HIDE);
    total = 6;
    for (auto &card : cards) {
        card->height = card->measure(w - 4) + Card::padding;
        card->y = total;
        total += card->height + visual::cardGap;
    }
    scroll = std::clamp(scroll, 0, std::max(0, total - h));
    SCROLLINFO info{};
    info.cbSize = sizeof(info);
    info.fMask = SIF_RANGE | SIF_PAGE | SIF_POS;
    info.nMin = 0;
    info.nMax = std::max(0, total - 1);
    info.nPage = h;
    info.nPos = scroll;
    SetScrollInfo(view, SB_VERT, &info, TRUE);
    RECT actual;
    GetClientRect(view, &actual);
    if (actual.right != r.right) {
        layoutCards();
        return;
    }
    for (auto &card : cards) {
        bool visible = card->y + card->height >= scroll - 200 && card->y <= scroll + h + 200;
        if (visible || card->entry.id == draggingID) {
            card->realize();
            ui::move(card->window, 2, card->y - scroll, w - 4, card->height);
            card->layout(w - 4);
        } else if (card->window) {
            DestroyWindow(card->window);
            card->image.reset();
        }
    }
}
bool App::dirty() const {
    return editing && (adding ? !trim(ui::text(editor)).empty() : ui::text(editor) != original);
}
void App::beginEdit(const Entry *entry) {
    leaveSettings();
    history = false;
    if (entry && editing && !adding && editingID == entry->id) {
        layout();
        SetFocus(editor);
        return;
    }
    if (dirty()) {
        setStatus(L"请先保存或取消当前编辑");
        layout();
        SetFocus(editor);
        return;
    }
    editing = true;
    adding = entry == nullptr;
    editingID = entry ? entry->id : "";
    original = entry ? ui::wide(entry->body()) : L"";
    SetWindowTextW(editor, original.c_str());
    original = ui::text(editor);
    SendMessageW(editor, EM_EMPTYUNDOBUFFER, 0, 0);
    SendMessageW(editor, EM_SETSEL, 0, 0);
    layout();
    SetFocus(editor);
}
bool App::saveEdit() {
    if (!editing || composing(editor))
        return false;
    auto content = ui::text(editor);
    if (trim(content).empty()) {
        setStatus(adding ? L"内容不能为空，请继续编辑或取消" : L"内容不能为空；原便签未更改");
        return false;
    }
    auto bytes = ui::utf8(content);
    bool ok = false;
    if (adding) {
        char *id = cbn_create_note(core, bytes.c_str());
        ok = id != nullptr;
        cbn_free_string(id);
    } else
        ok = cbn_save_note(core, editingID.c_str(), bytes.c_str()) == CbnSuccess;
    if (!ok) {
        setStatus(L"保存失败，草稿已保留，请重试");
        return false;
    }
    if (adding && !trim(ui::text(search)).empty())
        SetWindowTextW(search, L"");
    cancelEdit();
    loadEntries();
    return true;
}
void App::cancelEdit() {
    editing = false;
    adding = false;
    editingID.clear();
    original.clear();
    SetWindowTextW(editor, L"");
    SendMessageW(editor, EM_EMPTYUNDOBUFFER, 0, 0);
    layout();
    SetFocus(add);
}
bool App::recognitionDraft(const std::wstring &content) {
    if (updateUIActive || !IsWindowEnabled(window)) return false;
    const bool occupied = editing && (!adding || !ui::text(editor).empty() || composing(editor));
    leaveSettings();
    if (history) setHistory(false);
    show();
    if (occupied) {
        layout();
        SetFocus(editor);
        setStatus(L"请先保存或取消原草稿");
        return false;
    }
    beginEdit();
    ui::setPlainText(editor, content);
    setStatus(L"已转为草稿，请确认后保存");
    return true;
}
bool App::confirmQuit() {
    if (shots.ocr.edited() && MessageBoxW(shots.ocr.window, L"退出并丢弃修改后的识别文字？", L"提取文字",
                                         MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES)
        return false;
    if (!dirty())
        return true;
    int choice = MessageBoxW(window, L"当前便签有未保存的编辑。是否保存后退出？", L"保存便签",
                             MB_YESNOCANCEL | MB_ICONQUESTION);
    return choice == IDNO || (choice == IDYES && saveEdit());
}
void App::setHistory(bool value) {
    if (value && !settings.clipboard)
        return;
    history = value;
    armedID.clear();
    SetWindowTextW(search, L"");
    loadEntries(true);
    layout();
}
void App::copy(const Entry &entry) {
    if (!clipboard::write(window, entry.body(), entry.kind == "image")) {
        setStatus(L"复制失败，请重试");
        return;
    }
    setStatus(L"已复制全文");
}
void App::toggleFavorite(const Entry &entry) {
    const bool favorite = !entry.favorite;
    if (cbn_set_history_favorite(core, entry.id.c_str(), favorite ? 1 : 0) != CbnSuccess) {
        setStatus(L"收藏状态保存失败，请重试");
        return;
    }
    int position = scroll;
    loadEntries();
    scroll = position;
    layoutCards();
    if (IsWindowVisible(quick))
        loadQuick();
    setStatus(favorite ? L"已收藏，清理历史时会保留" : L"已取消收藏");
}
void App::erase(const Entry &entry) {
    if (!entry.history && editing && editingID == entry.id) {
        setStatus(L"请先保存或取消此便签的编辑，再删除");
        return;
    }
    auto now = GetTickCount64();
    if (armedID != entry.id || now >= deleteDeadline) {
        armedID = entry.id;
        InvalidateRect(window, nullptr, FALSE);
        deleteDeadline = now + 3000;
        SetTimer(window, DeleteTimer, 3000, nullptr);
        for (auto &card : cards) {
            if (!card->window)
                continue;
            ui::buttons[card->deleteButton].danger = card->entry.id == entry.id;
            InvalidateRect(card->window, nullptr, FALSE);
            InvalidateRect(card->deleteButton, nullptr, FALSE);
        }
        return;
    }
    bool ok = (entry.history ? cbn_delete_history_entry(core, entry.id.c_str())
                             : cbn_delete_note(core, entry.id.c_str())) == CbnSuccess;
    armedID.clear();
    KillTimer(window, DeleteTimer);
    if (ok) {
        loadEntries();
        if (IsWindowVisible(quick))
            loadQuick();
    } else
        setStatus(L"删除失败，请重试");
}
void App::moveNote(const std::string &id, const char *before) {
    if (!trim(ui::text(search)).empty())
        return;
    if (cbn_move_note(core, id.c_str(), before) != CbnSuccess) {
        setStatus(L"排序保存失败，原顺序已保留");
        return;
    }
    int position = scroll;
    loadEntries();
    scroll = position;
    layoutCards();
}
void App::stepNote(const std::string &id, int offset) {
    auto found = std::find_if(entries.begin(), entries.end(), [&](const auto &e) { return e.id == id; });
    if (found == entries.end())
        return;
    auto index = found - entries.begin();
    if (index + offset < 0 || index + offset >= static_cast<ptrdiff_t>(entries.size()))
        return;
    std::string before =
        offset < 0 ? entries[index - 1].id
                   : (index + 2 < static_cast<ptrdiff_t>(entries.size()) ? entries[index + 2].id : "");
    moveNote(id, before.empty() ? nullptr : before.c_str());
}
void App::applyPanelLevel() {
    const bool topmost = pinned && !updateUIActive;
    // Avoid reordering an already-normal window on no-activation paths.
    if (((GetWindowLongPtrW(window, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0) != topmost)
        SetWindowPos(window, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}
void App::setPinned(bool enabled) {
    if (pinned == enabled)
        return;
    if (enabled) {
        RECT frame;
        GetWindowRect(window, &frame);
        sizeBeforePin = {frame.right - frame.left, frame.bottom - frame.top};
        dpiBeforePin = GetDpiForWindow(window);
    }
    pinned = enabled;
    const LONG_PTR style = GetWindowLongPtrW(window, GWL_STYLE);
    SetWindowLongPtrW(window, GWL_STYLE, enabled ? style | WS_THICKFRAME : style & ~WS_THICKFRAME);
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    if (!enabled) {
        RECT current;
        GetWindowRect(window, &current);
        const int width = MulDiv(sizeBeforePin.cx, GetDpiForWindow(window), dpiBeforePin);
        const int height = MulDiv(sizeBeforePin.cy, GetDpiForWindow(window), dpiBeforePin);
        if (current.right - current.left != width || current.bottom - current.top != height)
            fitPanelSize(width, height, false);
        sizeBeforePin = {};
    }
    hoverStarted = exitStarted = 0;
    if (enabled && targetAlpha == 0)
        fade(true);
    if (!enabled && !settings.fixedDisplay())
        hoverOpened = true;
    applyPanelLevel();
    auto &button = ui::buttons[pin];
    button.selected = pinned;
    button.glyph = pinned ? ui::Icon::Pinned : ui::Icon::Pin;
    button.description = pinned ? L"取消固定，停止边缘缩放并恢复自动收起规则" : L"固定面板，鼠标离开不收起；拖动顶部移动，拖动边缘调整大小";
    SetWindowTextW(pin, button.description.c_str());
    TOOLINFOW info{};
    info.cbSize = sizeof(info);
    info.uFlags = TTF_IDISHWND;
    info.hwnd = window;
    info.uId = reinterpret_cast<UINT_PTR>(pin);
    info.lpszText = button.description.data();
    SendMessageW(button.tooltip, TTM_UPDATETIPTEXTW, 0, reinterpret_cast<LPARAM>(&info));
    InvalidateRect(pin, nullptr, FALSE);
}
void App::show(bool top, bool activate) {
    if (shots.active()) return;
    if (top && (!settings.edgeRevealActive() || updateUIActive))
        return;
    if (!inSettings && (!loadedEntries || (history && !loadedHistory)))
        loadEntries(true);
    if (pinned && IsWindowVisible(window)) {
        if (!top && activate)
            SetForegroundWindow(window);
        if (targetAlpha == 0)
            fade(true);
        return;
    }
    POINT point;
    GetCursorPos(&point);
    auto screen = monitorAt(point);
    if (settings.fixedDisplay()) {
        MONITORINFO fixed{sizeof(fixed), {}, {}, 0};
        if (fixedMonitor && GetMonitorInfoW(fixedMonitor, &fixed))
            screen = fixed;
        else
            fixedMonitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST);
    }
    RECT area = screen.rcWork;
    hoverOpened = top;
    hoverMonitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST);
    // Move to the destination display first so GetDpiForWindow resolves its scale.
    applyPanelLevel();
    SetWindowPos(window, nullptr, area.left, area.top, 0, 0, SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE);
    int gap = ui::px(window, 8),
        width = std::min(ui::px(window, settings.width), static_cast<int>(area.right - area.left) - gap * 2);
    int height =
        std::min(ui::px(window, presentedHeight()), static_cast<int>(area.bottom - area.top) - gap * 2);
    int x = point.x + ui::px(window, 12), y = point.y + ui::px(window, 12);
    if (x + width > area.right - gap)
        x = point.x - width - ui::px(window, 12);
    if (y + height > area.bottom - gap)
        y = point.y - height - ui::px(window, 12);
    x = std::clamp(x, static_cast<int>(area.left) + gap, static_cast<int>(area.right) - gap - width);
    y = std::clamp(y, static_cast<int>(area.top) + gap, static_cast<int>(area.bottom) - gap - height);
    if (top || settings.fixedDisplay()) {
        const auto &anchor = reveal::anchors[settings.fixedDisplay() ? settings.fixedPosition : settings.revealPosition];
        x = static_cast<int>(
            reveal::origin(area.left, area.right, width, anchor[0]));
        y = static_cast<int>(
            reveal::origin(area.top, area.bottom, height, anchor[1]));
    }
    SetWindowPos(window, nullptr, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE);
    layout();
    if (!IsWindowVisible(window)) {
        alpha = ui::animationsEnabled ? 0 : 255;
        SetLayeredWindowAttributes(window, 0, static_cast<BYTE>(alpha), LWA_ALPHA);
    }
    ShowWindow(window, top || !activate ? SW_SHOWNOACTIVATE : SW_SHOW);
    if (!top && activate) {
        SetForegroundWindow(window);
        if (!inSettings) SetFocus(editing && !history ? editor : search);
    }
    fade(true);
    SetTimer(window, VisualTimer, 60, nullptr);
}
void App::resizePanel(bool useSettings) {
    applyPanelLevel();
    RECT current;
    GetWindowRect(window, &current);
    const int width = pinned && !useSettings ? current.right - current.left : ui::px(window, settings.width);
    const int height = pinned && !useSettings ? current.bottom - current.top : ui::px(window, presentedHeight());
    fitPanelSize(width, height, !pinned && (hoverOpened || settings.fixedDisplay()));
    if (pinned && useSettings) {
        GetWindowRect(window, &current);
        sizeBeforePin = {current.right - current.left, current.bottom - current.top};
        dpiBeforePin = GetDpiForWindow(window);
    }
}
void App::fitPanelSize(int width, int height, bool alignToAnchor) {
    RECT current;
    GetWindowRect(window, &current);
    POINT center{(current.left + current.right) / 2, (current.top + current.bottom) / 2};
    RECT area = monitorAt(center).rcWork;
    int gap = ui::px(window, 8);
    width = std::min(width, static_cast<int>(area.right - area.left) - gap * 2);
    height = std::min(height, static_cast<int>(area.bottom - area.top) - gap * 2);
    int x = std::clamp(static_cast<int>(current.left), static_cast<int>(area.left) + gap,
                       static_cast<int>(area.right) - width - gap);
    int y = std::clamp(static_cast<int>(current.top), static_cast<int>(area.top) + gap,
                       static_cast<int>(area.bottom) - height - gap);
    if (alignToAnchor) {
        const auto &anchor = reveal::anchors[settings.fixedDisplay() ? settings.fixedPosition : settings.revealPosition];
        x = static_cast<int>(
            reveal::origin(area.left, area.right, width, anchor[0]));
        y = static_cast<int>(
            reveal::origin(area.top, area.bottom, height, anchor[1]));
    }
    SetWindowPos(window, nullptr, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE);
    layout();
}
void App::hide() {
    setPinned(false);
    armedID.clear();
    fade(false);
}
void App::fade(bool visible) {
    targetAlpha = visible ? 255 : 0;
    fadeFrom = alpha;
    fadeStarted = GetTickCount64();
    if (!ui::animationsEnabled || fadeFrom == targetAlpha) {
        alpha = targetAlpha;
        SetLayeredWindowAttributes(window, 0, static_cast<BYTE>(alpha), LWA_ALPHA);
        if (!visible) {
            ShowWindow(window, SW_HIDE);
            hoverOpened = false;
            KillTimer(window, VisualTimer);
        }
        KillTimer(window, FadeTimer);
        return;
    }
    SetTimer(window, FadeTimer, 15, nullptr);
}
void App::tickFade() {
    double t = ui::animationsEnabled ? std::min(1.0, (GetTickCount64() - fadeStarted) / double(targetAlpha ? 150 : 120)) : 1.0;
    double ease = 1 - std::pow(1 - t, 3);
    alpha = fadeFrom + static_cast<int>((targetAlpha - fadeFrom) * ease);
    SetLayeredWindowAttributes(window, 0, static_cast<BYTE>(alpha), LWA_ALPHA);
    if (t >= 1) {
        KillTimer(window, FadeTimer);
        if (!targetAlpha) {
            ShowWindow(window, SW_HIDE);
            hoverOpened = false;
            KillTimer(window, VisualTimer);
        }
    }
}
void App::hover() {
    if (pinned || shots.active() || !IsWindowEnabled(window)) {
        hoverStarted = exitStarted = 0;
        return;
    }
    if (!settings.edgeRevealActive() || updateUIActive)
        return;
    POINT point;
    GetCursorPos(&point);
    auto screen = monitorAt(point);
    auto monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST);
    // The hidden panel may still belong to another monitor with a different scale.
    UINT dpiX = GetDpiForWindow(window), dpiY = dpiX;
    GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY);
    int width = MulDiv(settings.revealWidth, dpiX, 96);
    auto r = screen.rcMonitor;
    bool zone = reveal::contains(settings.revealPosition, point.x, point.y, r.left, r.top, r.right, r.bottom,
                                 width, MulDiv(24, dpiX, 96));
    auto now = GetTickCount64();
    if (zone) {
        exitStarted = 0;
        if (!IsWindowVisible(window) && !IsWindowVisible(quick)) {
            if (monitor != hoverMonitor) {
                hoverMonitor = monitor;
                hoverStarted = now;
            } else if (!hoverStarted)
                hoverStarted = now;
            int delay = settings.revealDelay;
            HWND foreground = GetForegroundWindow();
            RECT r{};
            DWORD pid = 0;
            GetWindowThreadProcessId(foreground, &pid);
            GetWindowRect(foreground, &r);
            if (settings.fullscreenGuard && pid != GetCurrentProcessId() && r.left <= screen.rcMonitor.left &&
                r.top <= screen.rcMonitor.top && r.right >= screen.rcMonitor.right &&
                r.bottom >= screen.rcMonitor.bottom)
                delay = std::max(delay, 450);
            if (hoverStarted && now - hoverStarted >= static_cast<ULONGLONG>(delay)) {
                show(true);
                hoverStarted = 0;
            }
        } else if (hoverOpened) {
            if (monitor != hoverMonitor)
                show(true);
            else if (targetAlpha == 0)
                fade(true);
        }
        return;
    }
    hoverStarted = 0;
    if (!IsWindowVisible(window) || !allowsAutomaticHide()) {
        exitStarted = 0;
        return;
    }
    RECT bounds;
    GetWindowRect(window, &bounds);
    InflateRect(&bounds, ui::px(window, 4), ui::px(window, 4));
    if (PtInRect(&bounds, point) || (GetAsyncKeyState(VK_LBUTTON) & 0x8000) || GetCapture() || dirty() ||
        inSettings) {
        exitStarted = 0;
        if (targetAlpha == 0)
            fade(true);
        return;
    }
    if (!exitStarted)
        exitStarted = now;
    if (now - exitStarted >= static_cast<ULONGLONG>(settings.hideDelay)) {
        hide();
        exitStarted = 0;
    }
}
void App::applyTheme() {
    ui::themeIndex = settings.theme;
    ui::detectAppearance();
    for (HWND root : {window, quick, shots.ocr.window, shots.window}) {
        if (!root) continue; // A null parent enumerates unrelated desktop windows.
        EnumChildWindows(
            root,
            [](HWND child, LPARAM) -> BOOL {
                wchar_t name[64]{};
                GetClassNameW(child, name, 64);
                if (wcscmp(name, MSFTEDIT_CLASS) == 0)
                    ui::styleEdit(child);
                InvalidateRect(child, nullptr, TRUE);
                return TRUE;
            },
            0);
        InvalidateRect(root, nullptr, FALSE);
    }
}
void App::saveSettings() {
    if (!testing && !settings.save())
        setStatus(L"设置保存失败，请检查用户配置权限");
}
void App::captureCommand(int slot) {
    if (shots.active() || updateUIActive || !IsWindowEnabled(window)) return;
    switch (slot) {
    case capture_keys::Screenshot: screenshot(screen::Mode::Area); break;
    case capture_keys::TextCapture: screenshot(screen::Mode::Text); break;
    case capture_keys::WindowCapture: screenshot(screen::Mode::Window); break;
    case capture_keys::FullCapture: screenshot(screen::Mode::Full); break;
    case capture_keys::LongCapture: screenshot(screen::Mode::Long); break;
    case capture_keys::PinCapture: screenshot(screen::Mode::Pin); break;
    case capture_keys::ClipboardOCR: shots.ocr.currentClipboard(); break;
    case capture_keys::FileOCR: shots.ocr.file(); break;
    case capture_keys::PinClipboard:
        try { shots.pins.fromClipboard(window); }
        catch (const std::exception &e) {
            MessageBoxW(window, ui::wide(e.what()).c_str(), L"剪贴板贴图", MB_ICONWARNING);
        }
        break;
    }
}
void App::screenshot(screen::Mode mode) {
    if (updateUIActive || !IsWindowEnabled(window)) return;
    stopRecording();
    if (IsWindowVisible(window) && (alpha != 255 || !targetAlpha)) {
        alpha = 255;
        fade(true);
    }
    try {
        shots.begin(mode);
    } catch (const std::exception &e) {
        MessageBoxW(window, ui::wide(e.what()).c_str(), L"截图失败", MB_OK | MB_ICONWARNING);
    }
}
void App::stopRecording(UINT key, UINT modifiers) {
    if (!recording) return;
    auto &pending = recording->pending;
    if (key) {
        pending.key = key;
        pending.modifiers = modifiers;
        setStatus(L"点击应用保存录制的快捷键");
    }
    SetWindowTextW(recording->recorder, shortcutName(pending.key, pending.modifiers).c_str());
    recording = nullptr;
}
bool App::registerShortcut(ShortcutSlot slot, Settings::Shortcut binding) {
    if (slot != QuickKey || settings.clipboard) {
        if (settings.conflict(slot, binding) != capture_keys::Count) return false;
    }
    if (slot >= capture_keys::Area) return true;
    auto &current = shortcuts[slot];
    if (!binding.enabled || (slot == QuickKey && !settings.clipboard)) {
        if (current.id) UnregisterHotKey(window, current.id);
        current.id = 0;
        return true;
    }
    for (const auto &other : shortcuts) {
        if (other.id && other.key == binding.key && other.modifiers == binding.modifiers)
            return &other == &current;
    }
    // Alternate IDs per action so a failed registration leaves the old key live.
    const UINT base = 1 + 2 * slot;
    const UINT next = current.id == base ? base + 1 : base;
    if (!RegisterHotKey(window, next, binding.modifiers | MOD_NOREPEAT, binding.key))
        return false;
    if (current.id) UnregisterHotKey(window, current.id);
    current.id = next;
    current.key = binding.key;
    current.modifiers = binding.modifiers;
    return true;
}
void App::optionsChanged() {
    hoverStarted = exitStarted = 0;
    if (settings.edgeRevealActive())
        SetTimer(window, HoverTimer, 60, nullptr);
    else
        KillTimer(window, HoverTimer);
    startClipboard();
    if (!settings.clipboard && history)
        setHistory(false);
    if (!settings.clipboard && quick)
        ShowWindow(quick, SW_HIDE);
    if (!registerShortcut(QuickKey, {settings.key, settings.modifiers, settings.shortcut}))
        setStatus(L"快捷键不可用，请更换按键后应用");
    for (int i = ScreenshotKey; i < capture_keys::Area; ++i)
        if (!registerShortcut(i, settings.shortcutFor(i)))
            setStatus(std::wstring(capture_keys::definitions[i].label) + L"快捷键冲突，请在截图设置中更换");
    SetWindowTextW(shortcutHint, shortcutName(settings.key, settings.modifiers).c_str());
    layout();
    applyTheme();
}
void App::openSettings() {
    inSettings = true;
    recording = nullptr;
    buildSettings();
    if (presentedHeight() != settings.height) resizePanel();
    else layout();
    SetFocus(back);
}
bool App::commitSettingsEnter(const MSG &message, bool imeComposing, bool ctrlDown, bool altDown) {
    if (restoring || !inSettings || message.message != WM_KEYDOWN || message.wParam != VK_RETURN ||
        imeComposing || ctrlDown || altDown ||
        std::find(settingsFields.begin(), settingsFields.end(), message.hwnd) == settingsFields.end() ||
        !IsWindowEnabled(message.hwnd) || !IsWindowVisible(message.hwnd))
        return false;
    auto found = changes.find(message.hwnd);
    if (found == changes.end()) return false;
    auto action = found->second;
    action();
    return true;
}
void App::buildSettings() {
    const bool restoreCategoryFocus = IsChild(settingsView, GetFocus());
    HWND activeCategory = nullptr;
    restoring = true;
    changes.clear();
    spinChanges.clear();
    settingsFields.clear();
    for (HWND control : settingsControls)
        DestroyWindow(control);
    settingsControls.clear();
    settingsPositions.clear();
    settingsGroups.clear();
    clipboardControls.clear();
    edgeControls.clear();
    hideDelayControls.clear();
    changes.clear();
    for (auto &hotkey : shortcuts) hotkey.recorder = nullptr;
    recording = nullptr;
    settingsScroll = 0;
    auto trailing = [](int inset = 0) { return SettingsEdge(16 - inset, 1); };
    auto place = [&](HWND w, SettingsEdge left, int y, SettingsEdge right, int height) {
        settingsControls.push_back(w);
        settingsPositions.push_back({w, left, right, y, height});
        return w;
    };
    back = place(ui::button(
                     settingsView, L"返回",
                     [this] {
                         recording = nullptr;
                         leaveSettings();
                         if (history && !loadedHistory) loadEntries(true);
                         layout();
                         SetFocus(editing && !history ? editor : gear);
                     },
                     ui::Icon::Back),
                 12, 12, 40, 28);
    for (int category = 0; category < 4; ++category) {
        const wchar_t *titles[] = {L"面板", L"剪贴板", L"通用", L"截图"};
        HWND tab = place(ui::button(settingsView, titles[category],
                                    [this, category] {
                                        settingsCategory = category;
                                        buildSettings();
                                    }),
                         {16, category, 4}, 58, {14, category + 1, 4}, 28);
        if (settingsCategory == category) activeCategory = tab;
        ui::buttons[tab].navigation = true;
        ui::buttons[tab].selected = settingsCategory == category;
    }
    int y = 104;
    auto heading = [&](const wchar_t *title) {
        if (!settingsGroups.empty())
            settingsGroups.back().second = y - 8;
        HWND label = ui::control(settingsView, L"STATIC", title);
        SetPropW(label, L"GroupHeading", reinterpret_cast<HANDLE>(1));
        place(label, 32, y, trailing(4), 24);
        y += 30;
        settingsGroups.emplace_back(y - 2, y);
    };
    auto toggle = [&](const wchar_t *label, bool *value,
                      std::function<void()> extra = std::function<void()>{}) {
        HWND w = ui::button(settingsView, label, {});
        ui::buttons[w].action = [this, w, value, extra] {
            *value = !*value;
            if (extra)
                extra();
            saveSettings();
            optionsChanged();
            ui::setSelected(w, *value);
            refreshSettingsAvailability();
        };
        ui::buttons[w].toggle = true;
        ui::buttons[w].selected = *value;
        place(w, 16, y, trailing(), 36);
        y += 44;
        return w;
    };
    auto shortcutControls = [&](int first, int end) {
        HWND selector = nullptr;
        if (end - first > 1) {
            selector = place(ui::control(settingsView, L"COMBOBOX", L"", WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL),
                             22, y, trailing(6), 260);
            for (int i = first; i < end; ++i)
                SendMessageW(selector, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(capture_keys::definitions[i].label));
            SendMessageW(selector, CB_SETCURSEL, 0, 0);
            y += 36;
        }
        const auto slot = [selector, first, end] {
            int index = selector ? static_cast<int>(SendMessageW(selector, CB_GETCURSEL, 0, 0)) : 0;
            return std::clamp(first + index, first, end - 1);
        };
        HWND enabled = place(ui::button(settingsView, first == QuickKey ? L"启用全局快捷键" : L"启用此快捷键", {}),
                             16, y, trailing(), 36);
        ui::buttons[enabled].toggle = true;
        y += 40;
        HWND recorder = place(ui::button(settingsView, L"", {}), 16, y, trailing(), 32);
        for (int i = first; i < end; ++i) {
            shortcuts[i].recorder = recorder;
            shortcuts[i].pending = settings.shortcutFor(i);
        }
        auto refresh = [this, slot, enabled, recorder] {
            auto binding = shortcuts[slot()].pending;
            ui::setSelected(enabled, binding.enabled);
            SetWindowTextW(recorder, shortcutName(binding.key, binding.modifiers).c_str());
        };
        refresh();
        if (selector) changes[selector] = [this, refresh, slot] {
            stopRecording();
            refresh();
            const auto saved = settings.shortcutFor(slot());
            setStatus(std::wstring(capture_keys::definitions[slot()].label) +
                      (saved.enabled ? L" · " : L" · 已关闭 · ") + shortcutName(saved.key, saved.modifiers));
        };
        auto apply = [this, slot, refresh](Settings::Shortcut binding, bool keepPending = false) {
            stopRecording();
            const int index = slot();
            if (!registerShortcut(index, binding)) {
                const int conflict = settings.conflict(index, binding);
                setStatus(conflict == capture_keys::Count ? L"快捷键已被占用，原设置已保留" :
                          std::wstring(L"与「") + capture_keys::definitions[conflict].label + L"」冲突，已保留原键");
                shortcuts[index].pending = settings.shortcutFor(index);
                refresh();
                return;
            }
            if (index == QuickKey) {
                settings.key = binding.key;
                settings.modifiers = binding.modifiers;
                settings.shortcut = binding.enabled;
                SetWindowTextW(shortcutHint, shortcutName(binding.key, binding.modifiers).c_str());
            } else settings.bindings.values[index] = binding;
            if (keepPending) shortcuts[index].pending.enabled = binding.enabled;
            else shortcuts[index].pending = binding;
            refresh();
            const auto &pending = shortcuts[index].pending;
            if (pending.key != binding.key || pending.modifiers != binding.modifiers)
                setStatus(L"开关已更新，点击应用保存录制的按键");
            else setStatus(binding.enabled ? L"快捷键已启用" : L"快捷键已保存，当前关闭");
            saveSettings();
        };
        ui::buttons[enabled].action = [this, slot, apply] {
            auto binding = settings.shortcutFor(slot());
            binding.enabled = !binding.enabled;
            apply(binding, true);
        };
        ui::buttons[recorder].action = [this, slot] {
            auto *target = &shortcuts[slot()];
            const bool cancel = recording == target;
            stopRecording();
            if (cancel) return;
            recording = target;
            SetWindowTextW(target->recorder, slot() != QuickKey ? L"请按快捷键，再点此处取消" : L"请按快捷键，Esc 取消");
            SetFocus(target->recorder);
        };
        y += 40;
        place(ui::button(settingsView, L"应用", [this, apply, slot] { apply(shortcuts[slot()].pending); }),
              16, y, {12, 1, 2}, 30);
        place(ui::button(settingsView, L"恢复默认", [apply, slot] { apply(capture_keys::definitions[slot()].preset); }),
              {20, 1, 2}, y, trailing(), 30);
        y += 46;
    };
    auto combo = [&](const wchar_t *label, const std::vector<std::wstring> &labels,
                     const std::vector<int> &values, int selected, std::function<void(int)> change) {
        place(ui::control(settingsView, L"STATIC", label), 22, y + 6, 152, 24);
        HWND w = ui::control(settingsView, L"COMBOBOX", L"", WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL);
        for (const auto &text : labels)
            SendMessageW(w, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(text.c_str()));
        auto found = std::find(values.begin(), values.end(), selected);
        SendMessageW(w, CB_SETCURSEL, found == values.end() ? 0 : found - values.begin(), 0);
        place(w, 154, y, trailing(), 200); // Dropdown height does not determine layout row height.
        changes[w] = [this, w, values, change] {
            auto index = SendMessageW(w, CB_GETCURSEL, 0, 0);
            if (index < 0 || static_cast<size_t>(index) >= values.size())
                return;
            change(values[index]);
            saveSettings();
            optionsChanged();
        };
        y += 42;
        return w;
    };
    auto delayControl = [&](const wchar_t *label, int *value) {
        place(ui::control(settingsView, L"STATIC", label), 22, y + 5, 142, 24);
        HWND field = place(ui::control(settingsView, L"EDIT", panel_delay::format(*value).c_str(),
                                       WS_TABSTOP | ES_AUTOHSCROLL, WS_EX_CLIENTEDGE),
                           154, y, trailing(72), 28);
        settingsFields.push_back(field);
        place(ui::control(settingsView, L"STATIC", L"秒"), trailing(64), y + 5, trailing(40), 24);
        HWND spin = place(ui::control(settingsView, UPDOWN_CLASSW, L"", UDS_ARROWKEYS),
                          trailing(36), y, trailing(12), 28);
        SendMessageW(spin, UDM_SETBUDDY, reinterpret_cast<WPARAM>(field), 0);
        // The buddy holds decimal seconds; our callback owns its text and value.
        SendMessageW(spin, UDM_SETRANGE32, 0, 10000);
        auto commit = [this, field, value](int delta) {
            auto parsed = panel_delay::parse(ui::text(field));
            if (parsed) {
                *value = panel_delay::step(*parsed, delta);
                saveSettings();
                hoverStarted = exitStarted = 0;
            }
            SetWindowTextW(field, panel_delay::format(*value).c_str());
        };
        changes[field] = [commit] { commit(0); };
        spinChanges[spin] = [commit](int delta) { commit(delta); };
        y += 42;
    };
    int hoverControlsStart = 0, hoverControlsEnd = 0, hideControlsStart = 0, hideControlsEnd = 0;
    if (settingsCategory == 0) {
        heading(L"展示方式");
        combo(L"展示方式", {L"边缘唤起", L"固定展示"}, {0, 1}, static_cast<int>(settings.displayMode), [this](int v) {
            settings.displayMode = reveal::displayMode(v);
            hoverOpened = false;
            if (settings.fixedDisplay()) {
                fixedMonitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
                show(false, false);
            } else {
                fixedMonitor = nullptr;
            }
            PostMessageW(window, Rebuild, 1, 0);
        });
        y += 10;
        if (settings.fixedDisplay()) {
            heading(L"固定展示");
            place(ui::control(settingsView, L"STATIC", L"启动后保持展示，不响应边缘悬停，也不自动收起。"), 22, y, trailing(6), 40);
            y += 44;
            combo(L"固定位置",
                  {L"顶部中央", L"底部中央", L"左侧中央", L"右侧中央", L"左上角", L"右上角", L"左下角", L"右下角", L"屏幕中央"},
                  {0, 1, 2, 3, 4, 5, 6, 7, 8}, settings.fixedPosition, [this](int v) {
                      settings.fixedPosition = v;
                      show(false, false);
                  });
        } else {
            heading(L"边缘唤起");
            toggle(L"边缘悬停唤起", &settings.topReveal);
            combo(
                L"唤起位置",
                {L"顶部中央", L"底部中央", L"左侧中央", L"右侧中央", L"左上角", L"右上角", L"左下角", L"右下角"},
                {0, 1, 2, 3, 4, 5, 6, 7}, settings.revealPosition, [this](int v) {
                    settings.revealPosition = v;
                    hoverStarted = exitStarted = 0;
                    if (hoverOpened)
                        resizePanel();
                });
            hoverControlsStart = y;
            toggle(L"全屏应用中提高触发门槛", &settings.fullscreenGuard);
            combo(L"触发范围", {L"窄（160）", L"标准（240）", L"宽（360）", L"更宽（480）"}, {160, 240, 360, 480},
                  settings.revealWidth, [this](int v) { settings.revealWidth = v; });
            delayControl(L"展开延迟", &settings.revealDelay);
            y += 10;
            heading(L"自动收起");
            toggle(L"鼠标移开后自动收起", &settings.autoHide);
            hideControlsStart = y;
            delayControl(L"收起延迟", &settings.hideDelay);
            hideControlsEnd = y;
            place(ui::control(settingsView, L"STATIC", L"0.00–10.00 秒；每步 0.05 秒，0 表示立即。"), 22, y, trailing(6), 40);
            y += 44;
            hoverControlsEnd = y;
        }
        y += 10;
        heading(L"面板尺寸");
        HWND preset = combo(L"快捷尺寸", {L"简约", L"标准", L"舒适", L"宽大", L"最大"}, {0, 1, 2, 3, 4}, 1,
              [this](int v) {
                  settings.width = visual::presets[v][0];
                  settings.height = visual::presets[v][1];
                  resizePanel(true);
                  PostMessageW(window, Rebuild, 1, 0);
              });
        auto refreshPreset = [this, preset] {
            int index = 0;
            for (const auto &size : visual::presets) {
                if (settings.width == size[0] && settings.height == size[1]) break;
                ++index;
            }
            const int custom = static_cast<int>(std::size(visual::presets));
            if (SendMessageW(preset, CB_GETCOUNT, 0, 0) > custom)
                SendMessageW(preset, CB_DELETESTRING, custom, 0);
            if (index == custom)
                SendMessageW(preset, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"自定义"));
            SendMessageW(preset, CB_SETCURSEL, index, 0);
        };
        refreshPreset();
        auto dimension = [&](const wchar_t *name, int *value, int minimum, int maximum) {
            place(ui::control(settingsView, L"STATIC", name), 22, y + 5, 142, 24);
            HWND field = place(ui::control(settingsView, L"EDIT", std::to_wstring(*value).c_str(),
                                           WS_TABSTOP | ES_AUTOHSCROLL, WS_EX_CLIENTEDGE),
                               154, y, trailing(40), 28);
            settingsFields.push_back(field);
            HWND spin = place(ui::control(settingsView, UPDOWN_CLASSW, L"", UDS_ARROWKEYS),
                              trailing(36), y, trailing(12), 28);
            SendMessageW(spin, UDM_SETBUDDY, reinterpret_cast<WPARAM>(field), 0);
            SendMessageW(spin, UDM_SETRANGE32, minimum, maximum);
            SendMessageW(spin, UDM_SETPOS32, 0, *value);
            auto commit = [this, field, spin, value, minimum, maximum, refreshPreset](int delta) {
                const auto text = trim(ui::text(field));
                wchar_t *end = nullptr;
                errno = 0;
                const long long parsed = std::wcstoll(text.c_str(), &end, 10);
                const bool valid = end != text.c_str() && *end == L'\0' && errno != ERANGE;
                const int base = valid ? static_cast<int>(std::clamp(parsed, static_cast<long long>(minimum),
                                                                   static_cast<long long>(maximum))) : *value;
                const int next = static_cast<int>(std::clamp(static_cast<long long>(base) + 10LL * delta,
                                                            static_cast<long long>(minimum), static_cast<long long>(maximum)));
                const bool changed = *value != next;
                *value = next;
                SetWindowTextW(field, std::to_wstring(*value).c_str());
                SendMessageW(spin, UDM_SETPOS32, 0, *value);
                refreshPreset();
                if (changed) {
                    saveSettings();
                    resizePanel(true);
                }
            };
            changes[field] = [commit] { commit(0); };
            spinChanges[spin] = [commit](int delta) { commit(delta); };
            y += 42;
        };
        dimension(L"面板宽度", &settings.width, 320, 600);
        dimension(L"面板高度", &settings.height, 200, 900);
    } else if (settingsCategory == 1) {
        heading(L"剪贴板");
        toggle(L"启用剪贴板", &settings.clipboard);
        heading(L"全局快捷键");
        shortcutControls(QuickKey, ScreenshotKey);
        heading(L"内容采集");
        toggle(L"暂停剪贴板采集", &settings.paused);
        combo(L"采集间隔", {L"0.3 秒", L"0.5 秒", L"1 秒", L"2 秒"}, {300, 500, 1000, 2000},
              settings.interval, [this](int v) { settings.interval = v; });
        y += 10;
        heading(L"历史记录");
        combo(L"历史保留上限",
              {L"50 条", L"100 条", L"200 条", L"500 条", L"1000 条", L"2000 条", L"5000 条"},
              {50, 100, 200, 500, 1000, 2000, 5000}, settings.limit, [this](int v) {
                  settings.limit = v;
                  invalidateHistoryCache();
                  if (cbn_trim_history(core, v) != CbnSuccess)
                      setStatus(L"历史清理失败，请重试");
              });
        place(ui::button(settingsView, L"清空剪贴板历史…",
                         [this] {
                             if (MessageBoxW(window, L"清空剪贴板历史？收藏和便签不会删除。", L"清空历史",
                                             MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES)
                                 return;
                             if (cbn_clear_history(core) != CbnSuccess)
                                 setStatus(L"清空失败，请重试");
                             else {
                                 invalidateHistoryCache();
                                 if (history && !inSettings) loadEntries();
                                 if (IsWindowVisible(quick)) loadQuick();
                                 setStatus(L"剪贴板历史已清空");
                             }
                         }),
              16, y, trailing(), 34);
        y += 44;
    } else if (settingsCategory == 3) {
        heading(L"全局快捷键");
        shortcutControls(ScreenshotKey, capture_keys::Area);
        heading(L"截图内操作");
        shortcutControls(capture_keys::Area, capture_keys::Count);
        place(ui::control(settingsView, L"STATIC", L"支持单键或组合键。录制后点应用并开启。全局单键会占用其他应用中的同一按键。"),
              22, y, trailing(6), 62);
        y += 68;
        heading(L"离线提取文字");
        place(ui::button(settingsView, L"剪贴板图片", [this] { shots.ocr.currentClipboard(); }),
              16, y, {12, 1, 2}, 34);
        place(ui::button(settingsView, L"图片文件…", [this] { shots.ocr.file(); }),
              {20, 1, 2}, y, trailing(), 34);
        y += 44;
        place(ui::control(settingsView, L"STATIC", L"网页整页截图由浏览器管理，请在扩展程序的键盘快捷键中修改。"),
              22, y, trailing(6), 56);
        y += 64;
    } else {
        heading(L"主题外观");
        for (int i = 0; i < static_cast<int>(std::size(visual::themeNames)); ++i) {
            HWND swatch = ui::button(settingsView, visual::themeNames[i], [this, i] {
                settings.theme = i;
                saveSettings();
                applyTheme();
            });
            ui::buttons[swatch].swatch = i;
            place(swatch, {20, i, 6}, y, {12, i + 1, 6}, 56);
        }
        y += 62;
        place(ui::control(settingsView, L"STATIC", L"跟随系统切换浅色与深色\n选择后立即生效并自动保存"), 22,
              y, trailing(6), 44);
        y += 64;
        heading(L"软件更新");
        std::wstring version = L"当前版本 " + std::wstring(UpdateVersion);
        place(ui::control(settingsView, L"STATIC", version.c_str()), 22, y, trailing(6), 24);
        y += 32;
        toggle(L"自动检查更新", &settings.updateChecks, [this] { updates::automatic(settings.updateChecks); });
        place(ui::button(settingsView, L"检查更新…", [] { updates::check(); }), 16, y, {12, 1, 2}, 34);
        place(ui::button(settingsView, L"查看更新说明", [this] {
            ShellExecuteW(window, L"open", UpdateReleaseNotes, nullptr, nullptr, SW_SHOWNORMAL);
        }), {20, 1, 2}, y, trailing(), 34);
        y += 44;
        place(ui::control(settingsView, L"STATIC", L"每天后台检查新版。安装前会提示，并保留本地数据。"),
              22, y, trailing(6), 44);
        y += 54;
        heading(L"启动与快捷方式");
        toggle(L"登录时启动", &settings.launch, [this] {
            if (!Settings::launchAtLogin(settings.launch)) {
                settings.launch = !settings.launch;
                setStatus(L"无法更改登录启动，请重试");
            }
        });
        place(ui::button(settingsView, L"创建桌面快捷方式", [this] {
            HRESULT result = createDesktopShortcut();
            const wchar_t *message = SUCCEEDED(result) ? L"桌面快捷方式已创建。" :
                (result == HRESULT_FROM_WIN32(ERROR_FILE_EXISTS) || result == HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS))
                    ? L"桌面已有同名文件，未覆盖。请检查现有快捷方式，或重命名后重试。"
                    : L"无法创建桌面快捷方式，请检查桌面文件夹的写入权限。";
            MessageBoxW(window, message, L"桌面快捷方式", MB_OK | (SUCCEEDED(result) ? MB_ICONINFORMATION : MB_ICONWARNING));
        }), 16, y, trailing(), 34);
        y += 44;
        heading(L"数据存储");
        char *currentPath = cbn_storage_path(core);
        std::wstring storagePath = currentPath ? ui::wide(currentPath) : L"存储位置不可用";
        if (currentPath) cbn_free_string(currentPath);
        place(ui::control(settingsView, L"EDIT", storagePath.c_str(), ES_READONLY | ES_AUTOHSCROLL),
              22, y, trailing(6), 32);
        y += 42;
        place(ui::control(settingsView, L"STATIC", L"自动迁移便签、历史、收藏和图片。请选择空文件夹。"),
              22, y, trailing(6), 44);
        y += 50;
        place(ui::button(settingsView, L"更改存储位置…", [this] {
            IFileOpenDialog *dialog = nullptr;
            if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                        IID_PPV_ARGS(&dialog)))) {
                setStatus(L"无法打开文件夹选择器，请重试");
                return;
            }
            DWORD options = 0;
            dialog->GetOptions(&options);
            dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
            dialog->SetTitle(L"选择新存储位置，已有数据将自动迁移");
            dialog->SetOkButtonLabel(L"迁移到此文件夹");
            bool attempted = false, success = false;
            if (SUCCEEDED(dialog->Show(window))) {
                IShellItem *item = nullptr;
                if (SUCCEEDED(dialog->GetResult(&item))) {
                    PWSTR folder = nullptr;
                    if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &folder))) {
                        attempted = true;
                        success = cbn_move_storage(core, ui::utf8(folder).c_str()) == CbnSuccess;
                        CoTaskMemFree(folder);
                    }
                    item->Release();
                }
            }
            dialog->Release();
            if (attempted) {
                MessageBoxW(window, success ? L"新存储位置已生效。" :
                    L"原存储位置保持不变。请选择没有同名数据库的可写文件夹，并检查剩余空间。",
                    success ? L"数据已迁移" : L"无法迁移数据", MB_OK | (success ? MB_ICONINFORMATION : MB_ICONERROR));
                PostMessageW(window, Rebuild, 1, 0);
            }
        }), 16, y, trailing(), 34);
        y += 44;
    }
    for (const auto &position : settingsPositions) {
        HWND control = position.control;
        auto title = ui::text(control);
        if (settingsCategory == 1 && control != back && title != L"启用剪贴板" && title != L"面板" &&
            title != L"剪贴板" && title != L"通用" && title != L"截图") {
            clipboardControls.push_back(control);
        }
        if (settingsCategory == 0 && position.top >= hoverControlsStart && position.top < hoverControlsEnd) {
            edgeControls.push_back(control);
        }
        if (settingsCategory == 0 && position.top >= hideControlsStart && position.top < hideControlsEnd)
            hideDelayControls.push_back(control);
    }
    if (!settingsGroups.empty())
        settingsGroups.back().second = y - 8;
    refreshSettingsAvailability();
    settingsTotal = y + 16;
    restoring = false;
    layoutSettings();
    if (restoreCategoryFocus) SetFocus(activeCategory);
    InvalidateRect(settingsView, nullptr, TRUE);
}
void App::refreshSettingsAvailability() {
    for (HWND w : clipboardControls) EnableWindow(w, settings.clipboard);
    for (HWND w : edgeControls) EnableWindow(w, settings.edgeRevealActive());
    for (HWND w : hideDelayControls) EnableWindow(w, settings.edgeRevealActive() && settings.autoHide);
}
void App::layoutSettings() {
    RECT r;
    GetClientRect(settingsView, &r);
    int h = MulDiv(r.bottom, 96, GetDpiForWindow(settingsView));
    settingsScroll = std::clamp(settingsScroll, 0, std::max(0, settingsTotal - h));
    SCROLLINFO info{};
    info.cbSize = sizeof(info);
    info.fMask = SIF_RANGE | SIF_PAGE | SIF_POS;
    info.nMax = std::max(0, settingsTotal - 1);
    info.nPage = h;
    info.nPos = settingsScroll;
    SetScrollInfo(settingsView, SB_VERT, &info, TRUE);
    GetClientRect(settingsView, &r); // The scrollbar may have appeared or disappeared.
    const int innerWidth = MulDiv(r.right, 96, GetDpiForWindow(settingsView)) - 32;
    for (const auto &position : settingsPositions) {
        HWND control = position.control;
        int left = position.left.resolve(innerWidth);
        ui::move(control, left, position.top - settingsScroll, position.right.resolve(innerWidth) - left, position.height);
        if (GetPropW(control, L"GroupHeading"))
            SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(ui::font(control, 14, true)), TRUE);
    }
}
void App::paintSettings() {
    ui::Paint p(settingsView);
    ui::panelBackground(p.dc, settingsView, p.bounds, ui::palette().background);
    {
        Gdiplus::Graphics g(p.dc);
        g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
        float scale = GetDpiForWindow(settingsView) / 96.f;
        for (auto [top, bottom] : settingsGroups) {
            ui::round(g, {19 * scale, (top - 24 - settingsScroll) * scale, 4 * scale, 16 * scale},
                      2 * scale, ui::highContrast ? ui::textColor() : ui::palette().accent);
            ui::round(g,
                      {16 * scale, (top - settingsScroll) * scale, p.bounds.right - 32 * scale, (bottom - top) * scale},
                      visual::cardRadius * scale, ui::palette().elevated, ui::palette().border, .5f * scale);
        }
    }
    const int width = MulDiv(p.bounds.right, 96, GetDpiForWindow(settingsView));
    ui::label(p.dc, settingsView, L"设置", ui::rect(settingsView, 48, 12 - settingsScroll, width - 96, 28), 18,
              ui::textColor(), DT_CENTER | DT_VCENTER | DT_SINGLELINE, true);
}
void App::startClipboard() {
    bool enabled = settings.clipboard && !settings.paused;
    if (enabled && !clipboardListening) {
        clipboardListening = AddClipboardFormatListener(window) != FALSE;
        seenSequence = GetClipboardSequenceNumber();
        if (!clipboardListening)
            setStatus(L"无法监听剪贴板，请重启后重试");
    }
    if (!enabled && clipboardListening) {
        RemoveClipboardFormatListener(window);
        clipboardListening = false;
        KillTimer(window, CaptureTimer);
    }
}
void App::capture() {
    KillTimer(window, CaptureTimer);
    if (!settings.clipboard || settings.paused)
        return;
    DWORD sequence = GetClipboardSequenceNumber();
    if (skipSequence(sequence)) {
        seenSequence = sequence;
        return;
    }
    auto content = clipboard::read(window);
    if (content.busy) {
        if (++captureRetries < 10)
            SetTimer(window, CaptureTimer, 100, nullptr);
        else
            setStatus(L"剪贴板被占用，未能读取本次内容");
        return;
    }
    captureRetries = 0;
    if (content.body.empty()) {
        seenSequence = sequence;
        return;
    }
    if (!storeClipboard(content.body, content.image, sequence))
        setStatus(L"剪贴板记录保存失败，请重试复制");
}
bool App::storeClipboard(const std::string &body, bool image, DWORD sequence) {
    auto result = image ? cbn_add_clipboard_image(core, body.c_str())
                        : cbn_add_clipboard_text(core, body.c_str(), nullptr);
    if (result != CbnSuccess) return false;
    seenSequence = sequence;
    cbn_trim_history(core, settings.limit);
    invalidateHistoryCache();
    if (history && !inSettings && (IsWindowVisible(window) || shots.active())) loadEntries();
    if (IsWindowVisible(quick)) loadQuick();
    return true;
}
void App::recordCopy(HWND owner, const std::string &body, bool image) {
    // This is a new user copy, unlike recopying a history row. The listener
    // skips ownSequence, so one successful write yields one explicit insert.
    if (!collects()) return;
    if (!storeClipboard(body, image, clipboard::ownSequence))
        MessageBoxW(owner, L"已复制，但未能保存到剪贴板历史。", L"剪贴板历史", MB_OK | MB_ICONINFORMATION);
}
void App::createQuick() {
    quick = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_CONTROLPARENT, L"ClipboardNotes.Quick",
                            L"剪贴板历史", WS_POPUP | WS_CLIPCHILDREN, 0, 0, 400, 376, nullptr, nullptr,
                            ui::instance, nullptr);
    if (!quick)
        throw std::runtime_error("Cannot create quick panel");
    quickSearch = ui::control(quick, L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL);
    SendMessageW(quickSearch, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"搜索剪贴板…"));
    quickList = ui::control(quick, L"LISTBOX", L"剪贴板历史，方向键选择，回车粘贴",
                            WS_TABSTOP | WS_VSCROLL | LBS_OWNERDRAWFIXED | LBS_HASSTRINGS | LBS_NOTIFY |
                                LBS_NOINTEGRALHEIGHT);
    SetWindowSubclass(quickList, quickListProc, 1, 0);
    quickEmpty = ui::control(quick, L"STATIC", L"", SS_CENTER | SS_CENTERIMAGE);
    quickStatus = ui::control(quick, L"STATIC", L"", SS_LEFT | SS_CENTERIMAGE | SS_ENDELLIPSIS);
    quickPaste = ui::button(quick, L"粘贴并返回 ↵", [this] { pasteQuick(true); }, ui::Icon::None, true);
    quickExpand = ui::button(
        quick, L"打开完整面板",
        [this] {
            ShowWindow(quick, SW_HIDE);
            show();
            setHistory(true);
        },
        ui::Icon::Expand);
}
void App::openQuick() {
    if (!settings.clipboard || updateUIActive)
        return;
    if (!quick) createQuick();
    if (IsWindowVisible(quick)) {
        ShowWindow(quick, SW_HIDE);
        returnToPrevious();
        return;
    }
    previous = GetForegroundWindow();
    if (previous == window)
        previous = nullptr;
    if (!settings.fixedDisplay() && !pinned)
        hide();
    SetWindowTextW(quickSearch, L"");
    POINT point;
    GetCursorPos(&point);
    auto screen = monitorAt(point);
    RECT a = screen.rcWork;
    SetWindowPos(quick, HWND_TOPMOST, a.left, a.top, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
    int w = std::min(ui::px(quick, 400), static_cast<int>(a.right - a.left) - 16),
        h = std::min(ui::px(quick, 376), static_cast<int>(a.bottom - a.top) - 16);
    int x = std::clamp(static_cast<int>(point.x) + 12, static_cast<int>(a.left) + 8,
                       static_cast<int>(a.right) - w - 8),
        y = std::clamp(static_cast<int>(point.y) + 12, static_cast<int>(a.top) + 8,
                       static_cast<int>(a.bottom) - h - 8);
    if (settings.fixedDisplay()) {
        const auto &anchor = reveal::anchors[settings.fixedPosition];
        x = static_cast<int>(reveal::origin(a.left, a.right, w, anchor[0]));
        y = static_cast<int>(reveal::origin(a.top, a.bottom, h, anchor[1]));
    }
    SetWindowPos(quick, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE);
    layoutQuick();
    loadQuick(false);
    ShowWindow(quick, SW_SHOW);
    SetForegroundWindow(quick);
    SetFocus(quickSearch);
}
void App::loadQuick(bool preserveSelection) {
    if (!quickList)
        return;
    const int oldRow = preserveSelection ? static_cast<int>(SendMessageW(quickList, LB_GETCURSEL, 0, 0)) : LB_ERR;
    const std::string oldID = oldRow >= 0 && oldRow < static_cast<int>(quickEntries.size())
                                  ? quickEntries[oldRow].id : "";
    quickPressedRow = LB_ERR;
    std::vector<Entry> loaded;
    std::pair<std::vector<Entry> *, bool> context{&loaded, true};
    auto query = ui::utf8(trim(ui::text(quickSearch)));
    const bool success = cbn_visit_history(core, query.c_str(), 50, visitHistory, &context) == CbnSuccess && context.second;
    if (!success) loaded.clear();
    quickEntries = std::move(loaded);
    SendMessageW(quickList, LB_RESETCONTENT, 0, 0);
    for (auto &entry : quickEntries)
        SendMessageW(quickList, LB_ADDSTRING, 0,
                     reinterpret_cast<LPARAM>(
                         ((entry.favorite ? std::wstring(L"★ ") : std::wstring()) +
                          (entry.kind == "image" ? std::wstring(L"图片") : entry.preview)).c_str()));
    if (!quickEntries.empty()) {
        auto selected = std::find_if(quickEntries.begin(), quickEntries.end(),
                                     [&](const Entry &entry) { return entry.id == oldID; });
        const int row = selected == quickEntries.end() ? std::clamp(oldRow, 0, static_cast<int>(quickEntries.size()) - 1)
                                                       : static_cast<int>(selected - quickEntries.begin());
        SendMessageW(quickList, LB_SETCURSEL, row, 0);
    }
    SetWindowTextW(quickEmpty, !success ? L"读取失败，请重新打开重试" :
                   (query.empty() ? L"还没有剪贴板记录，复制内容后会出现在这里" : L"没有匹配的内容，试试其他关键词"));
    if (quickEntries.empty() && (GetFocus() == quickList || GetFocus() == quickPaste))
        SetFocus(quickSearch);
    EnableWindow(quickPaste, !quickEntries.empty());
    ShowWindow(quickList, quickEntries.empty() ? SW_HIDE : SW_SHOW);
    ShowWindow(quickEmpty, quickEntries.empty() ? SW_SHOW : SW_HIDE);
    const auto count = quickEntries.size() == 50 ? L"前 50" : std::to_wstring(quickEntries.size());
    SetWindowTextW(quickStatus, (count + L" 条 · ↑↓ 选择 · Ctrl+C 复制").c_str());
    InvalidateRect(quick, nullptr, FALSE);
}
void App::layoutQuick() {
    if (!quickSearch)
        return;
    RECT r;
    GetClientRect(quick, &r);
    int w = MulDiv(r.right, 96, GetDpiForWindow(quick)), h = MulDiv(r.bottom, 96, GetDpiForWindow(quick));
    ui::shape(quick, visual::panelRadius);
    ui::move(quickSearch, 38, 18, w - 100, 22);
    ui::move(quickExpand, w - 40, 12, 32, 32);
    ui::move(quickList, 12, 56, w - 24, h - 106);
    ui::move(quickEmpty, 16, 56, w - 32, h - 106);
    ui::move(quickStatus, 12, h - 40, w - 162, 28);
    SendMessageW(quickStatus, WM_SETFONT, reinterpret_cast<WPARAM>(ui::font(quick, 11)), TRUE);
    ui::move(quickPaste, w - 144, h - 40, 132, 28);
    SendMessageW(quickList, LB_SETITEMHEIGHT, 0, ui::px(quick, 46));
}
void App::drawQuick(DRAWITEMSTRUCT *item) {
    if (item->itemID >= quickEntries.size())
        return;
    const auto &entry = quickEntries[item->itemID];
    bool selected = (item->itemState & ODS_SELECTED) != 0;
    const auto &palette = ui::palette();
    ui::background(item->hDC, item->rcItem, palette.elevated);
    if (selected) {
        Gdiplus::Graphics g(item->hDC);
        g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
        const auto &r = item->rcItem;
        float gap = static_cast<float>(ui::px(quick, 2));
        ui::round(g, {r.left + gap, r.top + gap, r.right - r.left - 2 * gap, r.bottom - r.top - 2 * gap},
                  static_cast<float>(ui::px(quick, 9)), palette.soft);
    }
    RECT title = item->rcItem;
    title.left += ui::px(quick, 10);
    title.top += ui::px(quick, 4);
    title.bottom = title.top + ui::px(quick, 22);
    auto preview = entry.kind == "image" ? std::wstring(L"图片") : entry.preview;
    std::replace(preview.begin(), preview.end(), L'\n', L' ');
    ui::label(item->hDC, quick, preview, title, 14, selected && ui::highContrast ? ui::onAccent() : ui::textColor());
    RECT detail = title;
    detail.top = title.bottom;
    detail.bottom += ui::px(quick, 16);
    ui::label(item->hDC, quick,
              std::wstring(entry.favorite ? L"已收藏 · " : L"") + (entry.kind == "image" ? L"图片 · " : L"文本 · ") +
                  timestampText(entry.timestamp), detail, 11,
              selected && ui::highContrast ? ui::onAccent() : ui::secondary());
    if (item->itemState & ODS_FOCUS)
        DrawFocusRect(item->hDC, &item->rcItem);
}
void App::returnToPrevious() {
    if (previous && IsWindow(previous))
        SetForegroundWindow(previous);
}
void App::pasteQuick(bool paste) {
    auto index = SendMessageW(quickList, LB_GETCURSEL, 0, 0);
    if (index < 0 || static_cast<size_t>(index) >= quickEntries.size())
        return;
    const auto entry = quickEntries[index];
    if (!clipboard::write(quick, entry.body(), entry.kind == "image")) {
        MessageBoxW(quick, L"复制失败，请重试。", L"剪贴板", MB_OK | MB_ICONERROR);
        return;
    }
    if (!paste) {
        SetWindowTextW(quickStatus, L"已复制到剪贴板");
        return;
    }
    ShowWindow(quick, SW_HIDE);
    returnToPrevious();
    pasteRetries = 0;
    SetTimer(window, PasteTimer, 30, nullptr);
}
void App::menu() {
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, 1, L"显示/隐藏面板");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 2, L"新建便签");
    if (settings.clipboard) {
        AppendMenuW(menu, MF_STRING, 3, L"打开剪贴板");
        AppendMenuW(menu, MF_STRING | (settings.paused ? MF_CHECKED : 0), 4, L"暂停采集");
    }
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    auto actionTitle = [this](ShortcutSlot slot, const wchar_t *title) {
        const auto &key = shortcuts[slot];
        return std::wstring(title) + (key.id ? L"\t" + shortcutName(key.key, key.modifiers) : L"");
    };
    for (int i = ScreenshotKey; i < capture_keys::Area; ++i)
        AppendMenuW(menu, MF_STRING, 100 + i, actionTitle(i, capture_keys::definitions[i].label).c_str());
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 5, L"打开设置");
    AppendMenuW(menu, MF_STRING, 7, L"检查更新…");
    AppendMenuW(menu, MF_STRING, 6, L"退出");
    POINT point;
    GetCursorPos(&point);
    SetForegroundWindow(window);
    int action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, point.x, point.y, 0, window, nullptr);
    DestroyMenu(menu);
    PostMessageW(window, WM_NULL, 0, 0);
    switch (action) {
    case 1:
        if (IsWindowVisible(window))
            hide();
        else
            show();
        break;
    case 2:
        show();
        if (history)
            setHistory(false);
        beginEdit();
        break;
    case 3:
        openQuick();
        break;
    case 4:
        settings.paused = !settings.paused;
        saveSettings();
        startClipboard();
        break;
    case 5:
        show();
        openSettings();
        break;
    default:
        if (action >= 100 + ScreenshotKey && action < 100 + capture_keys::Area) captureCommand(action - 100);
        break;
    case 7:
        updates::check();
        break;
    case 6:
        if (confirmQuit()) {
            closing = true;
            DestroyWindow(window);
        }
        break;
    }
}
std::map<COLORREF, HBRUSH> brushes;
LRESULT controlColor(HDC dc, bool surface) {
    auto c = ui::rgb(surface ? ui::palette().elevated : ui::palette().background);
    SetTextColor(dc, ui::rgb(ui::textColor()));
    if (!surface && ui::skyEnabled()) {
        SetBkMode(dc, TRANSPARENT);
        return reinterpret_cast<LRESULT>(GetStockObject(NULL_BRUSH));
    }
    SetBkColor(dc, c);
    if (!brushes.count(c))
        brushes[c] = CreateSolidBrush(c);
    return reinterpret_cast<LRESULT>(brushes[c]);
}
void updateDrop() {
    POINT point;
    GetCursorPos(&point);
    ScreenToClient(app->view, &point);
    int y = MulDiv(point.y, 96, GetDpiForWindow(app->view)) + app->scroll;
    app->dropIndex = static_cast<int>(app->cards.size());
    for (size_t i = 0; i < app->cards.size(); ++i)
        if (app->cards[i]->entry.id != app->draggingID && y < app->cards[i]->y + app->cards[i]->height / 2) {
            app->dropIndex = static_cast<int>(i);
            break;
        }
    InvalidateRect(app->view, nullptr, FALSE);
}
LRESULT CALLBACK gripProc(HWND w, UINT m, WPARAM a, LPARAM b, UINT_PTR, DWORD_PTR data) {
    auto *card = reinterpret_cast<Card *>(data);
    if (m == WM_LBUTTONDOWN && IsWindowEnabled(w)) {
        GetCursorPos(&app->dragStart);
        app->draggingID = card->entry.id;
        SetCapture(w);
        SetFocus(w);
        return 0;
    }
    if (m == WM_MOUSEMOVE && GetCapture() == w && !app->draggingID.empty()) {
        POINT point;
        GetCursorPos(&point);
        if (std::abs(point.x - app->dragStart.x) + std::abs(point.y - app->dragStart.y) > ui::px(w, 5)) {
            app->dragging = true;
            SetTimer(app->window, DragTimer, 50, nullptr);
            updateDrop();
            SetCursor(LoadCursorW(nullptr, IDC_SIZEALL));
        }
        return 0;
    }
    if (m == WM_LBUTTONUP && GetCapture() == w) {
        bool active = app->dragging;
        std::string id = app->draggingID, before;
        if (app->dropIndex >= 0 && app->dropIndex < static_cast<int>(app->cards.size()))
            before = app->cards[app->dropIndex]->entry.id;
        ReleaseCapture();
        app->dragging = false;
        app->draggingID.clear();
        app->dropIndex = -1;
        KillTimer(app->window, DragTimer);
        if (active)
            app->moveNote(id, before.empty() ? nullptr : before.c_str());
        InvalidateRect(app->view, nullptr, FALSE);
        return 0;
    }
    if (m == WM_CAPTURECHANGED) {
        app->dragging = false;
        app->draggingID.clear();
        app->dropIndex = -1;
        KillTimer(app->window, DragTimer);
        InvalidateRect(app->view, nullptr, FALSE);
    }
    if (m == WM_KEYDOWN && (GetKeyState(VK_MENU) & 0x8000) && (a == VK_UP || a == VK_DOWN)) {
        app->stepNote(card->entry.id, a == VK_UP ? -1 : 1);
        return 0;
    }
    if (m == WM_NCDESTROY)
        RemoveWindowSubclass(w, gripProc, 2);
    return DefSubclassProc(w, m, a, b);
}
LRESULT CALLBACK bodyProc(HWND w, UINT m, WPARAM a, LPARAM b, UINT_PTR, DWORD_PTR history) {
    if (m == WM_MOUSEWHEEL) {
        if (!history)
            return SendMessageW(app->view, m, a, b);
        SCROLLINFO info{};
        info.cbSize = sizeof(info);
        info.fMask = SIF_ALL;
        GetScrollInfo(w, SB_VERT, &info);
        int delta = GET_WHEEL_DELTA_WPARAM(a);
        if (info.nMax <= static_cast<int>(info.nPage) || (delta > 0 && info.nPos <= info.nMin) ||
            (delta < 0 && info.nPos >= info.nMax - static_cast<int>(info.nPage)))
            return SendMessageW(app->view, m, a, b);
    }
    if (m == WM_NCDESTROY)
        RemoveWindowSubclass(w, bodyProc, 3);
    return DefSubclassProc(w, m, a, b);
}
LRESULT CALLBACK cardProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    auto *card = reinterpret_cast<Card *>(GetWindowLongPtrW(w, GWLP_USERDATA));
    if (m == WM_NCCREATE) {
        card = static_cast<Card *>(reinterpret_cast<CREATESTRUCTW *>(b)->lpCreateParams);
        card->window = w;
        SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(card));
    }
    if (!card)
        return DefWindowProcW(w, m, a, b);
    try {
        switch (m) {
        case WM_CREATE:
            card->create();
            if (card->body)
                SetWindowSubclass(card->body, bodyProc, 3, card->entry.history);
            return 0;
        case WM_PAINT:
            card->paint();
            return 0;
        case WM_ERASEBKGND:
            return 1;
        case WM_DRAWITEM:
            ui::drawButton(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            return TRUE;
        case WM_COMMAND:
            ui::command(b);
            return 0;
        case WM_MOUSEWHEEL:
            return SendMessageW(app->view, m, a, b);
        case WM_CONTEXTMENU: {
            HMENU menu = CreatePopupMenu();
            if (!menu) return 0;
            const bool colorsOnly = !card->entry.history && b == -1 && reinterpret_cast<HWND>(a) == card->colorButton;
            if (!colorsOnly) {
                AppendMenuW(menu, MF_STRING, 1, L"复制全文");
                if (card->entry.kind == "image") AppendMenuW(menu, MF_STRING, 6, L"提取文字");
                if (!card->entry.history) {
                    AppendMenuW(menu, MF_STRING, 2, L"编辑便签");
                    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
                }
            }
            if (!card->entry.history) {
                for (size_t i = 0; i < std::size(papers); ++i)
                    AppendMenuW(menu, MF_STRING | (card->entry.color == papers[i].key ? MF_CHECKED : 0),
                                10 + i, papers[i].name);
                if (!colorsOnly) {
                    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
                    bool ordered = trim(ui::text(app->search)).empty();
                    AppendMenuW(menu, MF_STRING | (ordered ? 0 : MF_GRAYED), 3, L"上移");
                    AppendMenuW(menu, MF_STRING | (ordered ? 0 : MF_GRAYED), 4, L"下移");
                }
            }
            if (!colorsOnly) {
                AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
                AppendMenuW(menu, MF_STRING, 5, card->entry.history ? L"删除" : L"删除便签…");
            }
            POINT p;
            if (b == -1) {
                RECT anchor{};
                GetWindowRect(colorsOnly ? card->colorButton : card->deleteButton, &anchor);
                p = {anchor.left, anchor.bottom};
            } else {
                GetCursorPos(&p);
            }
            const Entry entry = card->entry;
            app->trackingCardMenu = true;
            UINT action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, p.x, p.y, 0, w, nullptr);
            app->trackingCardMenu = false;
            DestroyMenu(menu);
            // The modal menu pumps messages and can outlive the original HWND.
            if (action >= 10 && action < 10 + std::size(papers)) {
                for (auto &current : app->cards)
                    if (current->entry.id == entry.id && !current->entry.history && current->window)
                        current->applyColor(papers[action - 10]);
                return 0;
            }
            switch (action) {
            case 1:
                app->copy(entry);
                break;
            case 2:
                app->beginEdit(&entry);
                break;
            case 3:
                app->stepNote(entry.id, -1);
                break;
            case 4:
                app->stepNote(entry.id, 1);
                break;
            case 6:
                app->shots.ocr.history(entry.payload);
                break;
            case 5:
                app->erase(entry);
                break;
            }
            return 0;
        }
        case WM_NCDESTROY:
            card->window = nullptr;
            SetWindowLongPtrW(w, GWLP_USERDATA, 0);
            break;
        }
    } catch (...) {
        app->setStatus(L"操作失败，原数据已保留");
        if (m == WM_CREATE)
            return -1;
    }
    return DefWindowProcW(w, m, a, b);
}
int scrollPosition(HWND w, WPARAM a, int current, int page) {
    SCROLLINFO info{};
    info.cbSize = sizeof(info);
    info.fMask = SIF_TRACKPOS;
    GetScrollInfo(w, SB_VERT, &info);
    switch (LOWORD(a)) {
    case SB_LINEUP:
        return current - 24;
    case SB_LINEDOWN:
        return current + 24;
    case SB_PAGEUP:
        return current - page;
    case SB_PAGEDOWN:
        return current + page;
    case SB_THUMBTRACK:
    case SB_THUMBPOSITION:
        return info.nTrackPos;
    case SB_TOP:
        return 0;
    default:
        return current;
    }
}
LRESULT CALLBACK viewProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    try {
        switch (m) {
        case WM_NOTIFY: {
            const auto *header = reinterpret_cast<NMHDR *>(b);
            if (header->hwndFrom == app->noteMeasure && header->code == EN_REQUESTRESIZE) {
                const auto *request = reinterpret_cast<REQRESIZE *>(b);
                app->requestedTextHeight = request->rc.bottom - request->rc.top;
            }
            return 0;
        }
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT: {
            ui::Paint p(w);
            ui::panelBackground(p.dc, w, p.bounds, ui::palette().background);
            if (app->cards.empty() && (app->history || !app->editing)) {
                const bool searching = !trim(ui::text(app->search)).empty();
                if (app->history && !searching)
                    ui::label(p.dc, w, app->favoritesOnly ? L"暂无收藏，点击记录旁的星标即可收藏" : L"暂无剪贴板记录",
                              p.bounds, 14, ui::secondary(), DT_CENTER | DT_VCENTER | DT_SINGLELINE);
                else {
                    RECT title = p.bounds;
                    OffsetRect(&title, 0, -ui::px(w, 18));
                    ui::label(p.dc, w, searching ? L"没有找到匹配的内容" : L"记下此刻的想法", title, 15,
                              ui::textColor(), DT_CENTER | DT_VCENTER | DT_SINGLELINE, true);
                }
            }
            if (app->dragging) {
                int y = app->dropIndex < static_cast<int>(app->cards.size())
                            ? app->cards[app->dropIndex]->y - 4
                            : app->total - 4;
                RECT indicator =
                    ui::rect(w, 2, y - app->scroll, MulDiv(p.bounds.right, 96, GetDpiForWindow(w)) - 4, 2);
                ui::background(p.dc, indicator, ui::palette().accent);
            }
            return 0;
        }
        case WM_VSCROLL: {
            RECT r;
            GetClientRect(w, &r);
            app->scroll = scrollPosition(w, a, app->scroll, MulDiv(r.bottom, 96, GetDpiForWindow(w)));
            app->layoutCards();
            return 0;
        }
        case WM_MOUSEWHEEL:
            app->scroll -= GET_WHEEL_DELTA_WPARAM(a) / WHEEL_DELTA * 48;
            app->layoutCards();
            return 0;
        }
    } catch (...) {
        app->setStatus(L"列表显示失败，请重试");
    }
    return DefWindowProcW(w, m, a, b);
}
LRESULT CALLBACK settingsProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    try {
        switch (m) {
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT:
            app->paintSettings();
            return 0;
        case WM_DRAWITEM:
            ui::drawButton(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            return TRUE;
        case WM_CTLCOLORSTATIC:
            return controlColor(reinterpret_cast<HDC>(a), !GetPropW(reinterpret_cast<HWND>(b), L"GroupHeading"));
        case WM_CTLCOLOREDIT:
        case WM_CTLCOLORLISTBOX:
            return controlColor(reinterpret_cast<HDC>(a), true);
        case WM_NOTIFY: {
            auto *notification = reinterpret_cast<NMUPDOWN *>(b);
            if (notification && notification->hdr.code == UDN_DELTAPOS) {
                auto found = app->spinChanges.find(notification->hdr.hwndFrom);
                if (found != app->spinChanges.end()) {
                    if (!app->restoring) {
                        auto action = found->second;
                        action(notification->iDelta);
                    }
                    return TRUE; // The callback owns the text, stored value and native position.
                }
            }
            break;
        }
        case WM_COMMAND:
            if (app->restoring)
                return 0;
            if (ui::command(b))
                return 0;
            {
                auto found = app->changes.find(reinterpret_cast<HWND>(b));
                if (found != app->changes.end() &&
                    (HIWORD(a) == CBN_SELCHANGE || HIWORD(a) == EN_KILLFOCUS)) {
                    auto action = found->second;
                    action();
                }
                return 0;
            }
        case WM_VSCROLL: {
            if (b) return 0; // Child up/down notifications must not scroll the settings page.
            RECT r;
            GetClientRect(w, &r);
            app->settingsScroll =
                scrollPosition(w, a, app->settingsScroll, MulDiv(r.bottom, 96, GetDpiForWindow(w)));
            app->layoutSettings();
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        case WM_MOUSEWHEEL:
            app->settingsScroll -= GET_WHEEL_DELTA_WPARAM(a) / WHEEL_DELTA * 48;
            app->layoutSettings();
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
    } catch (...) {
        app->setStatus(L"设置操作失败，请重试");
    }
    return DefWindowProcW(w, m, a, b);
}
LRESULT CALLBACK quickListProc(HWND w, UINT m, WPARAM a, LPARAM b, UINT_PTR, DWORD_PTR) {
    if (m == WM_LBUTTONDOWN || m == WM_LBUTTONUP) {
        const auto hit = SendMessageW(w, LB_ITEMFROMPOINT, 0, b);
        const int row = LOWORD(hit);
        const POINT point{GET_X_LPARAM(b), GET_Y_LPARAM(b)};
        RECT bounds{};
        const bool onRow = !HIWORD(hit) && SendMessageW(w, LB_GETITEMRECT, row, reinterpret_cast<LPARAM>(&bounds)) != LB_ERR
                           && PtInRect(&bounds, point);
        if (m == WM_LBUTTONDOWN) {
            app->quickPressedRow = onRow ? row : LB_ERR;
            if (!onRow) return 0;
        } else {
            const bool activate = onRow && row == app->quickPressedRow;
            app->quickPressedRow = LB_ERR;
            auto result = DefSubclassProc(w, m, a, b);
            if (activate && IsWindowVisible(w) && row == SendMessageW(w, LB_GETCURSEL, 0, 0))
                app->pasteQuick(true);
            return result;
        }
    } else if (m == WM_CANCELMODE || m == WM_CAPTURECHANGED) {
        app->quickPressedRow = LB_ERR;
    }
    return DefSubclassProc(w, m, a, b);
}
LRESULT CALLBACK quickProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    try {
        switch (m) {
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT: {
            ui::Paint p(w);
            ui::panelBackground(p.dc, w, p.bounds, ui::palette().elevated);
            int width = MulDiv(p.bounds.right, 96, GetDpiForWindow(w));
            {
                Gdiplus::Graphics g(p.dc);
                g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
                ui::round(g, {.5f, .5f, p.bounds.right - 1.f, p.bounds.bottom - 1.f},
                          static_cast<float>(ui::px(w, visual::panelRadius)), ui::palette().elevated, ui::palette().border, 1, !ui::skyEnabled());
                const float scale = GetDpiForWindow(w) / 96.f;
                const bool focused = GetFocus() == app->quickSearch;
                ui::round(g, {10 * scale, 11 * scale, (width - 60) * scale, 34 * scale}, 17 * scale,
                          ui::palette().elevated, focused ? ui::palette().accent : ui::palette().border,
                          focused ? 2 * scale : scale);
                ui::icon(g, ui::Icon::Search, 18 * scale, 21 * scale, 14 * scale, ui::secondary());
            }
            return 0;
        }
        case WM_SIZE:
            app->layoutQuick();
            return 0;
        case WM_DPICHANGED: {
            auto *r = reinterpret_cast<RECT *>(b);
            SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                         SWP_NOZORDER | SWP_NOACTIVATE);
            app->layoutQuick();
            return 0;
        }
        case WM_SHOWWINDOW:
            if (!a && app->quickList) {
                app->quickEntries.clear();
                SendMessageW(app->quickList, LB_RESETCONTENT, 0, 0);
            }
            break;
        case WM_ACTIVATE:
            if (LOWORD(a) == WA_INACTIVE && !app->shots.active())
                ShowWindow(w, SW_HIDE);
            return 0;
        case WM_CLOSE:
            ShowWindow(w, SW_HIDE);
            app->returnToPrevious();
            return 0;
        case WM_MEASUREITEM:
            reinterpret_cast<MEASUREITEMSTRUCT *>(b)->itemHeight = ui::px(w, 46);
            return TRUE;
        case WM_DRAWITEM:
            if (reinterpret_cast<DRAWITEMSTRUCT *>(b)->hwndItem == app->quickList)
                app->drawQuick(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            else
                ui::drawButton(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            return TRUE;
        case WM_CTLCOLORSTATIC: {
            auto dc = reinterpret_cast<HDC>(a);
            auto brush = controlColor(dc, true);
            SetTextColor(dc, ui::rgb(ui::secondary()));
            return brush;
        }
        case WM_CTLCOLOREDIT:
        case WM_CTLCOLORLISTBOX:
            return controlColor(reinterpret_cast<HDC>(a), true);
        case WM_COMMAND:
            if (reinterpret_cast<HWND>(b) == app->quickSearch && (HIWORD(a) == EN_SETFOCUS || HIWORD(a) == EN_KILLFOCUS)) {
                InvalidateRect(w, nullptr, FALSE);
                return 0;
            }
            if (reinterpret_cast<HWND>(b) == app->quickSearch && HIWORD(a) == EN_CHANGE) {
                if (IsWindowVisible(w)) app->loadQuick(false);
                return 0;
            }
            ui::command(b);
            return 0;
        }
    } catch (...) {
        app->setStatus(L"剪贴板操作失败，请重试");
    }
    return DefWindowProcW(w, m, a, b);
}
LRESULT CALLBACK mainProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    if (!app)
        return DefWindowProcW(w, m, a, b);
    try {
        if (app->taskbarCreated && m == app->taskbarCreated)
            Shell_NotifyIconW(NIM_ADD, &app->tray);
        switch (m) {
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT:
            app->paint();
            return 0;
        case WM_SIZE:
            app->layout();
            return 0;
        case WM_NCCALCSIZE:
            return 0; // Keep the full client surface when native resizing is enabled.
        case WM_GETMINMAXINFO: {
            auto *limits = reinterpret_cast<MINMAXINFO *>(b);
            MONITORINFO monitor{sizeof(monitor), {}, {}, 0};
            GetMonitorInfoW(MonitorFromWindow(w, MONITOR_DEFAULTTONEAREST), &monitor);
            RECT area = monitor.rcWork;
            const int maxWidth = static_cast<int>(area.right - area.left) - ui::px(w, 16);
            const int maxHeight = static_cast<int>(area.bottom - area.top) - ui::px(w, 16);
            limits->ptMinTrackSize = {std::min(ui::px(w, 320), maxWidth), std::min(ui::px(w, 200), maxHeight)};
            limits->ptMaxTrackSize = {maxWidth, maxHeight};
            return 0;
        }
        case WM_NCHITTEST: {
            LRESULT hit = DefWindowProcW(w, m, a, b);
            POINT point{GET_X_LPARAM(b), GET_Y_LPARAM(b)};
            ScreenToClient(w, &point);
            if (app->pinned) {
                RECT bounds;
                GetClientRect(w, &bounds);
                const int border = ui::px(w, 6);
                const bool left = point.x < border, right = point.x >= bounds.right - border;
                const bool top = point.y < border, bottom = point.y >= bounds.bottom - border;
                if (top) return left ? HTTOPLEFT : (right ? HTTOPRIGHT : HTTOP);
                if (bottom) return left ? HTBOTTOMLEFT : (right ? HTBOTTOMRIGHT : HTBOTTOM);
                if (left) return HTLEFT;
                if (right) return HTRIGHT;
                hit = HTCLIENT;
            }
            if (hit == HTCLIENT && app->pinned && !app->inSettings &&
                point.y >= ui::px(w, 2) && point.y < ui::px(w, 52) &&
                ChildWindowFromPointEx(w, point, CWP_SKIPINVISIBLE | CWP_SKIPDISABLED) == w)
                return HTCAPTION;
            return hit;
        }
        case WM_DPICHANGED: {
            auto *r = reinterpret_cast<RECT *>(b);
            SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                         SWP_NOZORDER | SWP_NOACTIVATE);
            app->layout();
            if (app->settings.fixedDisplay() || app->pinned)
                app->resizePanel();
            return 0;
        }
        case WM_DISPLAYCHANGE:
            if (IsWindowVisible(w)) {
                if (app->pinned)
                    app->resizePanel();
                else
                    app->show(app->hoverOpened, false);
            }
            return 0;
        case WM_SETTINGCHANGE:
        case WM_SYSCOLORCHANGE:
        case WM_THEMECHANGED:
            app->applyTheme();
            if ((app->settings.fixedDisplay() || app->pinned) && IsWindowVisible(w))
                app->resizePanel();
            return 0;
        case WM_CTLCOLOREDIT:
            return controlColor(reinterpret_cast<HDC>(a), true);
        case WM_CTLCOLORSTATIC:
            return controlColor(reinterpret_cast<HDC>(a), false);
        case WM_DRAWITEM:
            ui::drawButton(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            return TRUE;
        case WM_COMMAND:
            if (reinterpret_cast<HWND>(b) == app->search && (HIWORD(a) == EN_SETFOCUS || HIWORD(a) == EN_KILLFOCUS)) {
                InvalidateRect(w, nullptr, FALSE);
                return 0;
            }
            if (reinterpret_cast<HWND>(b) == app->search && HIWORD(a) == EN_CHANGE) {
                app->armedID.clear();
                if (app->history)
                    app->loadEntries(true);
                else
                    app->rebuildCards();
                app->layout();
                return 0;
            }
            ui::command(b);
            return 0;
        case WM_HOTKEY:
            if (!a || !IsWindowEnabled(w) || app->updateUIActive) return 0;
            if (app->recording) {
                app->stopRecording(HIWORD(b), LOWORD(b) & (MOD_CONTROL | MOD_ALT | MOD_WIN | MOD_SHIFT));
                return 0;
            }
            // A registered single key arrives via WM_HOTKEY instead of WM_KEYDOWN.
            // Local actions take precedence only while a capture window has focus.
            if (!(LOWORD(b) & (MOD_CONTROL | MOD_ALT | MOD_WIN | MOD_SHIFT))) {
                HWND focused = GetForegroundWindow();
                if (focused && (focused == app->shots.window || app->shots.pins.images.count(focused)) &&
                    app->shots.keyboard(focused, HIWORD(b), 0)) return 0;
            }
            if (app->shots.active()) return 0;
            if (a == app->shortcuts[App::QuickKey].id) app->openQuick();
            else for (int i = App::ScreenshotKey; i < capture_keys::Area; ++i)
                if (a == app->shortcuts[i].id) { app->captureCommand(i); break; }
            return 0;
        case Rebuild:
            if (a == 1)
                app->buildSettings();
            else
                app->show();
            return 0;
        case WM_CLIPBOARDUPDATE:
            if (app->clipboardListening) {
                app->captureRetries = 0;
                SetTimer(w, CaptureTimer, app->settings.interval, nullptr);
            }
            return 0;
        case WM_TIMER:
            if (a == screen::Recognition::Timer)
                app->shots.ocr.poll();
            else if (a == HoverTimer)
                app->hover();
            else if (a == UpdateTimer) {
                if (!app->testing) updates::tick(app->settings.updateChecks);
            } else if (a == FadeTimer)
                app->tickFade();
            else if (a == CaptureTimer)
                app->capture();
            else if (a == DeleteTimer) {
                KillTimer(w, DeleteTimer);
                app->armedID.clear();
                InvalidateRect(w, nullptr, FALSE);
                for (auto &card : app->cards) {
                    if (!card->window)
                        continue;
                    ui::buttons[card->deleteButton].danger = false;
                    InvalidateRect(card->window, nullptr, FALSE);
                    InvalidateRect(card->deleteButton, nullptr, FALSE);
                }
            } else if (a == VisualTimer) {
                POINT point;
                GetCursorPos(&point);
                HWND under = WindowFromPoint(point);
                for (auto &card : app->cards) {
                    if (!card->window)
                        continue;
                    bool hovered = under == card->window || IsChild(card->window, under);
                    if (hovered != card->hovered) {
                        card->hovered = hovered;
                        if (hovered)
                            SetPropW(card->window, L"CardHovered", reinterpret_cast<HANDLE>(1));
                        else
                            RemovePropW(card->window, L"CardHovered");
                        if (card->body)
                            SendMessageW(card->body, EM_SETBKGNDCOLOR, 0,
                                         ui::rgb(ui::cardBackground(card->window)));
                        RedrawWindow(card->window, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
                    }
                }
            } else if (a == DragTimer) {
                if (!app->dragging) {
                    KillTimer(w, DragTimer);
                    return 0;
                }
                POINT p;
                GetCursorPos(&p);
                ScreenToClient(app->view, &p);
                RECT r;
                GetClientRect(app->view, &r);
                if (p.y < ui::px(app->view, 28))
                    app->scroll -= 12;
                else if (p.y > r.bottom - ui::px(app->view, 28))
                    app->scroll += 12;
                app->layoutCards();
                updateDrop();
            } else if (a == PasteTimer) {
                bool released =
                    !(GetAsyncKeyState(VK_CONTROL) & 0x8000) && !(GetAsyncKeyState(VK_MENU) & 0x8000) &&
                    !(GetAsyncKeyState(VK_SHIFT) & 0x8000) && !(GetAsyncKeyState(VK_LWIN) & 0x8000) &&
                    !(GetAsyncKeyState(VK_RWIN) & 0x8000);
                if (app->previous && GetForegroundWindow() == app->previous && released) {
                    KillTimer(w, PasteTimer);
                    INPUT input[4]{};
                    for (auto &event : input)
                        event.type = INPUT_KEYBOARD;
                    input[0].ki.wVk = VK_CONTROL;
                    input[1].ki.wVk = 'V';
                    input[2].ki.wVk = 'V';
                    input[2].ki.dwFlags = KEYEVENTF_KEYUP;
                    input[3].ki.wVk = VK_CONTROL;
                    input[3].ki.dwFlags = KEYEVENTF_KEYUP;
                    if (SendInput(4, input, sizeof(INPUT)) != 4) {
                        app->show();
                        app->setStatus(L"已复制；目标应用阻止直接粘贴，请手动 Ctrl+V");
                    }
                } else if (++app->pasteRetries >= 20) {
                    KillTimer(w, PasteTimer);
                    app->show();
                    app->setStatus(L"已复制；未能返回原应用，请手动 Ctrl+V");
                }
            }
            return 0;
        case TrayMessage:
            if (app->shots.active()) {
                if (b == WM_LBUTTONUP || b == WM_RBUTTONUP) SetForegroundWindow(app->shots.window);
                return 0;
            }
            if (b == WM_LBUTTONUP) {
                if (IsWindowVisible(w))
                    app->hide();
                else
                    app->show();
            }
            if (b == WM_RBUTTONUP)
                app->menu();
            return 0;
        case WM_ACTIVATE:
            if (LOWORD(a) == WA_INACTIVE) {
                app->stopRecording();
                app->armedID.clear();
                InvalidateRect(w, nullptr, FALSE);
                for (auto &card : app->cards) {
                    if (!card->window)
                        continue;
                    ui::buttons[card->deleteButton].danger = false;
                    InvalidateRect(card->window, nullptr, FALSE);
                    InvalidateRect(card->deleteButton, nullptr, FALSE);
                }
            }
            return 0;
        case WM_CLOSE:
            app->hide();
            return 0;
        case updates::CanInstall:
            if (app->shots.active() || app->shots.ocr.window) {
                app->setStatus(L"请先完成截图和文字识别，再安装更新");
                return FALSE;
            }
            if (app->dirty()) {
                app->show();
                app->setStatus(L"请先保存或取消便签编辑，再安装更新");
                return FALSE;
            }
            EnableWindow(w, FALSE);
            if (app->quick) EnableWindow(app->quick, FALSE);
            return TRUE;
        case updates::Lifecycle: {
            auto events = updates::transport().pending.drain();
            bool resume = false;
            // Reduce the whole batch before calling Win32 APIs, which can be
            // reentrant. Later callbacks must never overtake this FIFO prefix.
            for (const auto &record : events) {
                app->updateLifecycle.transition(record.event);
                resume = resume || record.event == update_lifecycle::Event::Error ||
                         record.event == update_lifecycle::Event::Dismissed;
            }
            bool accepted = true;
            if (b) accepted = app->updateLifecycle.transition(static_cast<update_lifecycle::Event>(a));
            app->updateUIActive = app->updateLifecycle.gate();
            app->hoverStarted = app->exitStarted = 0;
            if (app->updateUIActive && app->quick) ShowWindow(app->quick, SW_HIDE);
            app->applyPanelLevel();
            if (resume) SendMessageW(w, updates::Resume, 0, 0);
            if (!events.empty()) updates::transport().pending.acknowledge(events.back().ticket);
            return accepted ? TRUE : FALSE;
        }
        case updates::Resume:
            EnableWindow(w, TRUE);
            if (app->quick) EnableWindow(app->quick, TRUE);
            return 0;
        case updates::Shutdown:
            app->closing = true;
            DestroyWindow(w);
            return 0;
        case WM_QUERYENDSESSION:
            return !app->dirty() || app->saveEdit();
        case WM_DESTROY:
            updates::detach();
            Shell_NotifyIconW(NIM_DELETE, &app->tray);
            for (auto &hotkey : app->shortcuts)
                if (hotkey.id) UnregisterHotKey(w, hotkey.id);
            app->shots.shutdown();
            if (app->clipboardListening)
                RemoveClipboardFormatListener(w);
            PostQuitMessage(0);
            return 0;
        }
    } catch (...) {
        app->setStatus(L"操作失败，草稿已保留，请重试");
    }
    return DefWindowProcW(w, m, a, b);
}
#include "../tests/capture_ui.h"

void runUITest(App &state, const std::filesystem::path &output) {
    auto check = [](bool condition, const char *detail) {
        if (!condition)
            throw std::runtime_error(detail);
    };
    auto shot = [&](const wchar_t *name) {
        if (state.alpha != state.targetAlpha) {
            // Snap the elapsed clock to the settled frame before capturing this synchronous UI test.
            state.fadeStarted = GetTickCount64() - 160;
            state.tickFade();
        }
        RedrawWindow(state.window, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
        RECT r;
        GetClientRect(state.window, &r);
        state.applyPanelLevel();
        SetForegroundWindow(state.window);
        DwmFlush();
        HDC screen = GetDC(nullptr), memory = CreateCompatibleDC(screen);
        HBITMAP handle = CreateCompatibleBitmap(screen, r.right, r.bottom);
        HGDIOBJ previous = SelectObject(memory, handle);
        POINT origin{0, 0};
        ClientToScreen(state.window, &origin);
        BOOL painted =
            BitBlt(memory, 0, 0, r.right, r.bottom, screen, origin.x, origin.y, SRCCOPY | CAPTUREBLT);
        {
            Gdiplus::Bitmap image(handle, nullptr);
            const CLSID png = {0x557cf406, 0x1a04, 0x11d3, {0x9a, 0x73, 0, 0, 0xf8, 0x1e, 0xf3, 0x2e}};
            auto path = output / name;
            check(painted && image.Save(path.c_str(), &png, nullptr) == Gdiplus::Ok, "UI screenshot failed");
        }
        SelectObject(memory, previous);
        DeleteObject(handle);
        DeleteDC(memory);
        ReleaseDC(nullptr, screen);
    };
    std::filesystem::create_directories(output);
    auto isTopmost = [&] { return (GetWindowLongPtrW(state.window, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0; };
    check(!state.pinned && !isTopmost(), "Default panel unexpectedly topmost");
    check(!state.quick && !state.loadedEntries, "Edge startup eagerly loaded a hidden list or quick panel");
    for (bool enabled : {true, false}) {
        state.setPinned(enabled);
        for (auto mode : {reveal::DisplayMode::Edge, reveal::DisplayMode::Fixed}) {
            state.settings.displayMode = mode;
            state.show(false, false);
            state.resizePanel();
            check(isTopmost() == enabled, "Show/resize changed panel level preference");
        }
    }
    state.settings.displayMode = reveal::DisplayMode::Edge;
    // Test startup disables edge reveal. Enable it before simulating a hover.
    state.settings.topReveal = true;
    state.fixedMonitor = nullptr;
    state.show(true, false);
    RECT revealFrame{};
    GetWindowRect(state.window, &revealFrame);
    check(state.allowsAutomaticHide(), "Unpinned edge panel cannot auto-hide");
    state.trackingCardMenu = true;
    check(!state.allowsAutomaticHide(), "An open note menu must suspend auto-hide");
    state.trackingCardMenu = false;
    POINT headerPoint{ui::px(state.window, 192), ui::px(state.window, 26)};
    ClientToScreen(state.window, &headerPoint);
    auto headerHit = [&] {
        return SendMessageW(state.window, WM_NCHITTEST, 0, MAKELPARAM(headerPoint.x, headerPoint.y));
    };
    check(headerHit() != HTCAPTION, "Unpinned header unexpectedly allows dragging");
    ui::command(reinterpret_cast<LPARAM>(state.pin));
    check(state.pinned && !state.allowsAutomaticHide() && isTopmost() && headerHit() == HTCAPTION,
          "Header pin did not retain the panel and enable dragging");
    POINT pinPoint{0, 0};
    ClientToScreen(state.pin, &pinPoint);
    check(SendMessageW(state.window, WM_NCHITTEST, 0, MAKELPARAM(pinPoint.x + 10, pinPoint.y + 10)) != HTCAPTION,
          "Pin button was consumed by header dragging");
    SetWindowPos(state.window, nullptr, revealFrame.left + 30, revealFrame.top + 40, 0, 0,
                 SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE);
    RECT movedFrame{}, actualFrame{};
    GetWindowRect(state.window, &movedFrame);
    state.hover();
    state.show(true, false);
    GetWindowRect(state.window, &actualFrame);
    check(EqualRect(&actualFrame, &movedFrame), "Pinned reveal moved the dragged panel");
    ui::command(reinterpret_cast<LPARAM>(state.pin));
    check(!state.pinned && state.allowsAutomaticHide() && !isTopmost(), "Unpin did not restore auto-hide");
    state.hide();
    state.fadeStarted -= 200;
    state.tickFade();
    check(!IsWindowVisible(state.window) && !state.pinned, "Hidden panel retained pin state");
    state.show(true, false);
    GetWindowRect(state.window, &actualFrame);
    check(EqualRect(&actualFrame, &revealFrame), "Dragging overwrote the original reveal anchor");
    for (bool enabled : {true, false}) {
        state.setPinned(enabled);
        RECT bounds;
        GetWindowRect(state.window, &bounds);
        const int midX = (bounds.left + bounds.right) / 2, midY = (bounds.top + bounds.bottom) / 2;
        const std::pair<POINT, LRESULT> edges[] = {
            {{bounds.left + 2, midY}, HTLEFT}, {{bounds.right - 2, midY}, HTRIGHT},
            {{midX, bounds.top + 2}, HTTOP}, {{midX, bounds.bottom - 2}, HTBOTTOM},
            {{bounds.left + 2, bounds.top + 2}, HTTOPLEFT}, {{bounds.right - 2, bounds.top + 2}, HTTOPRIGHT},
            {{bounds.left + 2, bounds.bottom - 2}, HTBOTTOMLEFT}, {{bounds.right - 2, bounds.bottom - 2}, HTBOTTOMRIGHT}
        };
        for (const auto &edge : edges) {
            auto hit = SendMessageW(state.window, WM_NCHITTEST, 0, MAKELPARAM(edge.first.x, edge.first.y));
            check(enabled ? hit == edge.second : hit != edge.second, "Resize hit test disagrees with pin state");
        }
    }
    const int savedWidth = state.settings.width, savedHeight = state.settings.height;
    RECT normalFrame;
    GetWindowRect(state.window, &normalFrame);
    state.setPinned(true);
    MINMAXINFO limits{};
    SendMessageW(state.window, WM_GETMINMAXINFO, 0, reinterpret_cast<LPARAM>(&limits));
    RECT workArea = monitorAt({normalFrame.left, normalFrame.top}).rcWork;
    check(limits.ptMaxTrackSize.x == workArea.right - workArea.left - ui::px(state.window, 16) &&
          limits.ptMaxTrackSize.y == workArea.bottom - workArea.top - ui::px(state.window, 16),
          "Pinned expansion is still capped by the settings range");
    const int expandedWidth = std::min(ui::px(state.window, 800), static_cast<int>(limits.ptMaxTrackSize.x));
    const int expandedHeight = std::min(ui::px(state.window, 1000), static_cast<int>(limits.ptMaxTrackSize.y));
    SendMessageW(state.window, WM_ENTERSIZEMOVE, 0, 0);
    SetWindowPos(state.window, nullptr, 0, 0, expandedWidth, expandedHeight,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    SendMessageW(state.window, WM_EXITSIZEMOVE, 0, 0);
    check(state.settings.width == savedWidth && state.settings.height == savedHeight,
          "Temporary resizing overwrote normal dimensions");
    state.resizePanel();
    GetWindowRect(state.window, &actualFrame);
    check(actualFrame.right - actualFrame.left == expandedWidth && actualFrame.bottom - actualFrame.top == expandedHeight,
          "Pinned temporary size reverted during layout");
    const RECT expandedFrame = actualFrame;
    state.setPinned(false);
    GetWindowRect(state.window, &actualFrame);
    check(actualFrame.right - actualFrame.left == normalFrame.right - normalFrame.left &&
          actualFrame.bottom - actualFrame.top == normalFrame.bottom - normalFrame.top,
          "Unpin did not restore the original dimensions");
    check(actualFrame.left == expandedFrame.left && actualFrame.top == expandedFrame.top,
          "Unpin moved the panel away from its dragged position");
    for (auto mode : {reveal::DisplayMode::Edge, reveal::DisplayMode::Fixed}) {
        state.settings.displayMode = mode;
        state.show(false, false);
        GetWindowRect(state.window, &normalFrame);
        for (int cycle = 0; cycle < 2; ++cycle) {
            state.setPinned(true);
            SetWindowPos(state.window, nullptr, 0, 0, ui::px(state.window, 350), ui::px(state.window, 250),
                         SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
            state.setPinned(true);
            state.setPinned(false);
            GetWindowRect(state.window, &actualFrame);
            check(actualFrame.right - actualFrame.left == normalFrame.right - normalFrame.left &&
                  actualFrame.bottom - actualFrame.top == normalFrame.bottom - normalFrame.top,
                  "Repeated pinning lost the original dimensions");
        }
        state.setPinned(true);
        SetWindowPos(state.window, nullptr, 0, 0, expandedWidth, expandedHeight,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        state.hide();
        state.show(false, false);
        GetWindowRect(state.window, &actualFrame);
        check(!state.pinned && actualFrame.right - actualFrame.left == normalFrame.right - normalFrame.left &&
              actualFrame.bottom - actualFrame.top == normalFrame.bottom - normalFrame.top,
              "Hidden panel retained temporary dimensions");
    }
    state.settings.displayMode = reveal::DisplayMode::Edge;
    state.setPinned(true);
    state.settings.width = 468;
    state.settings.height = 480;
    state.resizePanel(true);
    GetWindowRect(state.window, &normalFrame);
    SetWindowPos(state.window, nullptr, 0, 0, ui::px(state.window, 350), ui::px(state.window, 250),
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    state.setPinned(false);
    GetWindowRect(state.window, &actualFrame);
    check(actualFrame.right - actualFrame.left == normalFrame.right - normalFrame.left &&
          actualFrame.bottom - actualFrame.top == normalFrame.bottom - normalFrame.top,
          "Explicit settings edits did not update the restored dimensions");
    state.settings.width = savedWidth;
    state.settings.height = savedHeight;
    state.resizePanel();
    state.setPinned(true);
    HWND previousUpdateOwner = updates::transport().owner.load();
    updates::attach(state.window);
    check(updates::begin(updates::Event::ManualBegin), "Manual update check did not acquire single-flight gate");
    check(!updates::begin(updates::Event::ManualBegin) && !updates::begin(updates::Event::AutoBegin),
          "Concurrent update check bypassed single-flight gate");
    updates::found();
    updates::dismissed(); // Old checking dialog closes before MSG_UPDATE_AVAILABLE is handled.
    check(state.updateUIActive && !isTopmost(), "Old checking dismissal released the found update gate");
    state.show(false, false);
    state.resizePanel();
    SendMessageW(state.window, updates::Resume, 0, 0);
    check(state.updateUIActive && !isTopmost(), "Update UI gate raised panel");
    updates::cancelled();
    check(state.updateUIActive && !isTopmost(), "Cancelled restored panel before dialog dismissal");
    updates::dismissed();
    check(!state.updateUIActive && isTopmost(), "Update dismissal did not restore topmost preference");
    check(updates::begin(updates::Event::ManualBegin), "Final dismissal left update check busy");
    updates::found();
    check(state.updateUIActive && !isTopmost(), "New update UI lost its gate after previous dismissal");
    state.setPinned(false);
    updates::cancelled();
    updates::dismissed();
    check(updates::begin(updates::Event::AutoBegin), "Automatic check did not acquire idle gate");
    updates::transport().pending.push(updates::Event::NotFound); // Model a failed callback wakeup.
    check(updates::begin(updates::Event::ManualBegin), "Begin did not drain pending completion before checking busy");
    updates::transport().pending.push(updates::Event::Error);
    updates::transport().pending.push(updates::Event::Dismissed);
    SendMessageW(state.window, updates::Lifecycle, 0, 0);
    SendMessageW(state.window, updates::Lifecycle, 0, 0); // Duplicate/late wakeup is harmless.
    check(!state.updateLifecycle.busy() && !state.updateUIActive, "Queued update completion left a stale gate");
    updates::attach(previousUpdateOwner);
    check(!isTopmost(), "Update dismissal ignored changed preference");
    state.show();
    for (auto preset : visual::presets) {
        state.settings.width = preset[0];
        state.settings.height = preset[1];
        state.resizePanel();
        RECT r;
        GetWindowRect(state.window, &r);
        POINT center{(r.left + r.right) / 2, (r.top + r.bottom) / 2};
        RECT area = monitorAt(center).rcWork;
        check(r.left >= area.left && r.top >= area.top && r.right <= area.right && r.bottom <= area.bottom,
              "Preset moved panel off screen");
    }
    state.settings.width = 404;
    state.settings.height = 600;
    state.resizePanel();
    {
        std::string longBody;
        for (int i = 0; i < 80; ++i)
            longBody += u8"中文长便签：随面板宽度自动换行，滚动外层列表即可阅读全部内容。\n";
        char *created = cbn_create_note(state.core, longBody.c_str());
        check(created != nullptr, "Adaptive note fixture failed");
        std::string longID = created;
        cbn_free_string(created);
        state.loadEntries();
        auto &card = state.cards.front();
        check(card->height > 224 && card->body, "Long note remained capped");
        check(!(GetWindowLongPtrW(card->body, GWL_STYLE) & WS_VSCROLL), "Note body has a nested scrollbar");
        check(card->measure(320) > card->measure(580), "Long note did not reflow at a wider width");
        SendMessageW(card->body, WM_MOUSEWHEEL, MAKEWPARAM(0, -WHEEL_DELTA), 0);
        check(state.scroll > 0, "Note text swallowed outer scrolling");
        check(cbn_delete_note(state.core, longID.c_str()) == CbnSuccess, "Adaptive fixture cleanup failed");
        state.loadEntries();
    }
    state.beginEdit();
    SetWindowTextW(state.editor, L"第一张便签\r\n中文、emoji 😀 和多行内容");
    check(state.saveEdit(), "Create note failed");
    state.beginEdit();
    SetWindowTextW(state.editor, L"第二张便签\r\n选择正文、复制全文、编辑、排序");
    check(state.saveEdit(), "Second note failed");
    check(state.entries.size() == 2, "Unexpected note count");
    check(state.entries.front().payload == state.cards.front()->entry.payload, "Card copied its note payload");
    {
        RECT field{}, addButton{}, text{}, actions{};
        GetWindowRect(state.search, &field);
        GetWindowRect(state.add, &addButton);
        check(field.right < addButton.left && field.top < addButton.bottom && field.bottom > addButton.top,
              "Search and new note must share a row");
        auto *card = state.cards.front().get();
        GetWindowRect(card->body, &text);
        LONG previous = 0;
        for (HWND button : {card->grip, card->colorButton, card->copyButton, card->editButton, card->deleteButton}) {
            check(IsWindowVisible(button) && GetWindowRect(button, &actions) && text.bottom <= actions.top &&
                  (!previous || previous < actions.left), "Missing or overlapping note actions");
            previous = actions.right;
        }
        SendMessageW(card->body, EM_SETSEL, 0, 1);
        CHARFORMAT2W first{};
        first.cbSize = sizeof(first);
        SendMessageW(card->body, EM_GETCHARFORMAT, SCF_SELECTION, reinterpret_cast<LPARAM>(&first));
        check((first.dwEffects & CFE_BOLD) && first.yHeight == 17 * 15, "Missing first-line heading");
        card->applyColor(papers[1]);
        state.applyTheme();
        CHARRANGE range{};
        SendMessageW(card->body, EM_EXGETSEL, 0, reinterpret_cast<LPARAM>(&range));
        check(range.cpMin == 0 && range.cpMax == 1, "Recoloring or theme changes lost text selection");
        const auto body = card->entry.body(), noteID = card->entry.id;
        check(state.loadEntries() && state.entries.front().color == "blue" && state.entries.front().id == noteID &&
              state.entries.front().body() == body, "Recoloring changed text or order, or did not persist");
        const std::wstring literal = LR"({\rtf1 测试})";
        ui::setNoteText(state.noteMeasure, literal);
        check(ui::text(state.noteMeasure) == literal, "Literal RTF syntax must remain plain text");
    }
    std::string id = state.entries.front().id, other = state.entries.back().id;
    ui::command(reinterpret_cast<LPARAM>(state.cards.front()->editButton));
    check(state.editingID == id && GetFocus() == state.editor, "One-click edit did not focus the note");
    check(!state.dirty(), "Newline normalization made a clean draft dirty");
    SetWindowTextW(state.editor, L"尚未保存的草稿");
    state.beginEdit(&state.entries.back());
    check(state.editingID == id, "Unsaved draft was replaced");
    state.openSettings();
    auto levelControl = std::find_if(state.settingsControls.begin(), state.settingsControls.end(), [](HWND control) {
        return ui::text(control) == L"主面板始终置顶";
    });
    check(levelControl == state.settingsControls.end(), "Legacy panel level setting is still visible");
    auto originalControls = state.settingsControls;
    const auto originalMode = state.settings.displayMode;
    for (bool enabled : {true, false}) {
        ui::command(reinterpret_cast<LPARAM>(state.pin));
        check(isTopmost() == enabled && state.pinned == enabled &&
              state.settings.displayMode == originalMode && state.settingsControls == originalControls &&
              ui::text(state.editor) == L"尚未保存的草稿", "Panel level toggle rebuilt content or changed mode");
    }
    ui::command(reinterpret_cast<LPARAM>(state.back));
    check(!state.inSettings && ui::text(state.editor) == L"尚未保存的草稿" && GetFocus() == state.editor,
          "Returning from settings did not restore the draft and editor focus");
    SendMessageW(state.editor, EM_SETSEL, 1, 3);
    state.openSettings();
    state.beginEdit();
    DWORD selectionStart = 0, selectionEnd = 0;
    SendMessageW(state.editor, EM_GETSEL, reinterpret_cast<WPARAM>(&selectionStart), reinterpret_cast<LPARAM>(&selectionEnd));
    check(!state.inSettings && IsWindowVisible(state.editor) && GetFocus() == state.editor &&
          ui::text(state.editor) == L"尚未保存的草稿" && selectionStart == 1 && selectionEnd == 3,
          "New note from settings must reveal the retained unsaved draft");
    for (int theme = 0; theme < 6; ++theme) {
        state.settings.theme = theme;
        state.applyTheme();
        check(ui::text(state.editor) == L"尚未保存的草稿" && GetFocus() == state.editor,
              "Theme discarded draft or focus");
    }
    SetWindowTextW(state.editor, L"  \r\n");
    check(!state.saveEdit() && state.editing, "Empty draft overwrote note");
    state.cancelEdit();
    state.moveNote(id, nullptr);
    check(state.entries.back().id == id, "Note order not persisted");
    SetWindowTextW(state.search, L"第一张");
    check(state.cards.size() == 1, "Search mismatch");
    state.moveNote(id, other.c_str());
    SetWindowTextW(state.search, L"");
    check(state.entries.back().id == id, "Search allowed reorder");
    for (int theme = 0; theme < 6; ++theme)
        for (int dark = 0; dark < 2; ++dark) {
            state.settings.theme = theme;
            state.applyTheme();
            ui::dark = dark != 0;
            EnumChildWindows(
                state.window,
                [](HWND child, LPARAM) -> BOOL {
                    wchar_t name[64]{};
                    GetClassNameW(child, name, 64);
                    if (wcscmp(name, MSFTEDIT_CLASS) == 0)
                        ui::styleEdit(child);
                    InvalidateRect(child, nullptr, FALSE);
                    return TRUE;
                },
                0);
            auto name = L"panel-" + std::to_wstring(theme) + (dark ? L"-dark.png" : L"-light.png");
            shot(name.c_str());
        }
    state.beginEdit(&state.entries.front());
    shot(L"editor.png");
    state.cancelEdit();
    state.settings.topReveal = true;
    state.openSettings();
    auto delayField = [&](const wchar_t *value) {
        auto found = std::find_if(state.settingsControls.begin(), state.settingsControls.end(), [&](HWND control) {
            wchar_t className[32]{};
            GetClassNameW(control, className, 32);
            return wcscmp(className, L"EDIT") == 0 && ui::text(control) == value;
        });
        check(found != state.settingsControls.end(), "Delay field missing");
        return *found;
    };
    HWND revealField = delayField(L"0.18"), hideField = delayField(L"0.30");
    {
        RECT originalSize{};
        GetWindowRect(state.window, &originalSize);
        SetFocus(revealField);
        SetWindowTextW(revealField, L"0.65");
        for (int width : {320, 600}) {
            SetWindowPos(state.window, nullptr, 0, 0, ui::px(state.window, width), ui::px(state.window, 330),
                         SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
            RECT viewport{};
            GetClientRect(state.settingsView, &viewport);
            for (const auto &position : state.settingsPositions) {
                RECT control{};
                GetWindowRect(position.control, &control);
                MapWindowPoints(nullptr, state.settingsView, reinterpret_cast<POINT *>(&control), 2);
                check(control.left >= 0 && control.right <= viewport.right + 1,
                      "Resized settings control extends beyond its viewport");
            }
            check(GetFocus() == revealField && ui::text(revealField) == L"0.65",
                  "Live resizing replaced the focused settings field");
        }
        state.settingsScroll = 96;
        state.layoutSettings();
        for (HWND control : state.settingsControls) {
            wchar_t name[32]{};
            GetClassNameW(control, name, 32);
            if (wcscmp(name, UPDOWN_CLASSW) != 0) continue;
            auto buddy = reinterpret_cast<HWND>(SendMessageW(control, UDM_GETBUDDY, 0, 0));
            RECT spin{}, field{};
            GetWindowRect(control, &spin);
            GetWindowRect(buddy, &field);
            check(spin.top == field.top && spin.left >= field.right, "Scrolling detached a stepper from its field");
        }
        SetWindowPos(state.window, nullptr, 0, 0, originalSize.right - originalSize.left, originalSize.bottom - originalSize.top,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        state.settingsScroll = 0;
        state.layoutSettings();
    }
    // Use the same preprocessor as the production GetMessage loop, before
    // IsDialogMessage/TranslateMessage can interpret Enter as a dialog action.
    MSG enter{};
    enter.message = WM_KEYDOWN;
    enter.wParam = VK_RETURN;
    for (auto target : {revealField, hideField}) {
        enter.hwnd = target;
        SetFocus(target);
        SetWindowTextW(target, L"1.25");
        check(state.commitSettingsEnter(enter, false, false, false) && GetFocus() == target &&
              ui::text(target) == L"1.25" &&
              (target == revealField ? state.settings.revealDelay : state.settings.hideDelay) == 1250,
              "Delay Enter did not commit or preserve focus");
        SetWindowTextW(target, L"invalid");
        check(state.commitSettingsEnter(enter, false, false, false) && GetFocus() == target &&
              ui::text(target) == L"1.25", "Delay Enter did not restore invalid input");
        SetWindowTextW(target, L"1.30");
        check(!state.commitSettingsEnter(enter, true, false, false) &&
              !state.commitSettingsEnter(enter, false, true, false) &&
              !state.commitSettingsEnter(enter, false, false, true) &&
              ui::text(target) == L"1.30", "Delay Enter consumed IME/modifier/non-target input");
        EnableWindow(target, FALSE);
        check(!state.commitSettingsEnter(enter, false, false, false), "Delay Enter consumed disabled field");
        EnableWindow(target, TRUE);
        ShowWindow(target, SW_HIDE);
        check(!state.commitSettingsEnter(enter, false, false, false), "Delay Enter consumed hidden field");
        ShowWindow(target, SW_SHOW);
        SetWindowTextW(target, L"1.25");
    }
    enter.hwnd = state.editor;
    check(!state.commitSettingsEnter(enter, false, false, false), "Delay Enter consumed non-target editor");
    enter.hwnd = revealField;
    enter.message = WM_KEYUP;
    check(!state.commitSettingsEnter(enter, false, false, false), "Delay Enter consumed key-up");
    enter.message = WM_KEYDOWN;
    enter.wParam = VK_TAB;
    check(!state.commitSettingsEnter(enter, false, false, false), "Delay Enter consumed other key");
    auto commitDelay = [&](HWND field, const wchar_t *text) {
        SetWindowTextW(field, text);
        SendMessageW(state.settingsView, WM_COMMAND, MAKEWPARAM(0, EN_KILLFOCUS), reinterpret_cast<LPARAM>(field));
    };
    commitDelay(revealField, L"1.25");
    check(state.settings.revealDelay == 1250 && ui::text(revealField) == L"1.25", "Custom delay was lost");
    for (auto invalid : {L"", L"NaN", L"inf", L"0.123", L"1e3"}) {
        commitDelay(revealField, invalid);
        check(state.settings.revealDelay == 1250 && ui::text(revealField) == L"1.25", "Invalid delay was saved");
    }
    commitDelay(revealField, L"12.00");
    check(state.settings.revealDelay == 10000, "Delay upper bound not clamped");
    commitDelay(revealField, L"-1.00");
    check(state.settings.revealDelay == 0, "Delay lower bound not clamped");
    commitDelay(revealField, L"0.18");
    HWND revealSpin = nullptr;
    for (const auto &[spin, action] : state.spinChanges) {
        (void)action;
        if (reinterpret_cast<HWND>(SendMessageW(spin, UDM_GETBUDDY, 0, 0)) == revealField)
            revealSpin = spin;
        HWND spinWindow = spin; // C++17 cannot capture a structured binding.
        check(std::any_of(state.settingsPositions.begin(), state.settingsPositions.end(),
                          [spinWindow](const auto &position) { return position.control == spinWindow; }),
              "Delay spin missing from scrolling layout");
    }
    check(revealSpin != nullptr, "Delay spin missing");
    state.settingsScroll = 100;
    NMUPDOWN delta{};
    delta.hdr.hwndFrom = revealSpin;
    delta.hdr.code = UDN_DELTAPOS;
    delta.iDelta = 1; // UDN_DELTAPOS: the Up arrow proposes a positive delta.
    check(SendMessageW(state.settingsView, WM_NOTIFY, 0, reinterpret_cast<LPARAM>(&delta)) == TRUE,
          "Delay spin did not suppress native buddy update");
    check(state.settings.revealDelay == 230 && ui::text(revealField) == L"0.23",
          "Delay up arrow did not increase by 0.05 seconds");
    delta.iDelta = -1; // Down proposes a negative delta.
    SendMessageW(state.settingsView, WM_NOTIFY, 0, reinterpret_cast<LPARAM>(&delta));
    check(state.settings.revealDelay == 180 && ui::text(revealField) == L"0.18",
          "Delay down arrow did not decrease by 0.05 seconds");
    delta.iDelta = 1;
    SendMessageW(state.settingsView, WM_NOTIFY, 0, reinterpret_cast<LPARAM>(&delta));
    SendMessageW(state.settingsView, WM_VSCROLL, SB_LINEDOWN, reinterpret_cast<LPARAM>(revealSpin));
    check(state.settingsScroll == 100, "Delay spin changed settings scroll");
    commitDelay(hideField, L"2.75");
    state.settings.autoHide = false;
    state.buildSettings();
    check(IsWindowEnabled(delayField(L"0.23")) && !IsWindowEnabled(delayField(L"2.75")),
          "Auto-hide did not disable only the hide delay");
    state.settings.topReveal = false;
    state.buildSettings();
    check(!IsWindowEnabled(delayField(L"0.23")) && !IsWindowEnabled(delayField(L"2.75")),
          "Disabled edge reveal left delay fields enabled");
    for (const auto &[spin, action] : state.spinChanges) {
        (void)action;
        if (std::find(state.edgeControls.begin(), state.edgeControls.end(), spin) != state.edgeControls.end())
            check(!IsWindowEnabled(spin), "Disabled edge reveal left delay spin enabled");
    }
    state.settings.topReveal = true;
    state.settings.autoHide = true;
    state.optionsChanged();
    state.buildSettings();
    check(state.settings.revealDelay == 230 && state.settings.hideDelay == 2750,
          "Unrelated setting overwrote custom delays");
    {
        const int originalWidth = state.settings.width, originalHeight = state.settings.height;
        HWND width = delayField(std::to_wstring(originalWidth).c_str());
        HWND height = delayField(std::to_wstring(originalHeight).c_str());
        HWND widthSpin = nullptr;
        for (const auto &[spin, action] : state.spinChanges) {
            (void)action;
            if (reinterpret_cast<HWND>(SendMessageW(spin, UDM_GETBUDDY, 0, 0)) == width) widthSpin = spin;
        }
        check(widthSpin != nullptr, "Width stepper is missing its change handler");
        for (auto invalid : {L"", L"invalid", L"450pt", L"450.5", L"999999999999999999999999"}) {
            commitDelay(width, invalid);
            check(state.settings.width == originalWidth && ui::text(width) == std::to_wstring(originalWidth),
                  "Invalid dimension input overwrote the last valid width");
        }
        SetFocus(width);
        SetWindowTextW(width, L"450");
        MSG enterSize{};
        enterSize.hwnd = width;
        enterSize.message = WM_KEYDOWN;
        enterSize.wParam = VK_RETURN;
        check(state.commitSettingsEnter(enterSize, false, false, false) && GetFocus() == width &&
              state.settings.width == 450 && ui::text(width) == L"450" &&
              SendMessageW(widthSpin, UDM_GETPOS32, 0, 0) == 450,
              "Dimension Enter did not commit and synchronize the stepper");
        NMUPDOWN resizeStep{};
        resizeStep.hdr.hwndFrom = widthSpin;
        resizeStep.hdr.code = UDN_DELTAPOS;
        for (int direction : {1, -1}) {
            resizeStep.iDelta = direction;
            check(SendMessageW(state.settingsView, WM_NOTIFY, 0, reinterpret_cast<LPARAM>(&resizeStep)) == TRUE,
                  "Dimension stepper did not suppress the native buddy update");
            const int expected = direction == 1 ? 460 : 450;
            RECT bounds{};
            GetClientRect(state.window, &bounds);
            check(state.settings.width == expected && ui::text(width) == std::to_wstring(expected) &&
                  bounds.right == ui::px(state.window, expected),
                  "Dimension stepper failed to apply ten-point steps to the window");
        }
        SetWindowTextW(width, L"470");
        check(!state.commitSettingsEnter(enterSize, true, false, false) &&
              !state.commitSettingsEnter(enterSize, false, true, false) &&
              state.settings.width == 450, "Dimension commit consumed IME or modified Enter");
        commitDelay(width, L"9000");
        check(state.settings.width == 600 && ui::text(width) == L"600", "Width was not clamped to its upper bound");
        commitDelay(height, L"-1");
        check(state.settings.height == 200 && ui::text(height) == L"200", "Height was not clamped to its lower bound");
        commitDelay(width, std::to_wstring(originalWidth).c_str());
        commitDelay(height, std::to_wstring(originalHeight).c_str());
    }
    for (int category = 0; category < 4; ++category) {
        state.settingsCategory = category;
        state.buildSettings();
        auto name = L"settings-" + std::to_wstring(category) + L".png";
        shot(name.c_str());
    }
    state.settings.displayMode = reveal::DisplayMode::Fixed;
    state.settings.topReveal = true; // A retained edge opt-in must never override fixed mode.
    state.settingsCategory = 0;
    state.optionsChanged();
    state.buildSettings();
    state.show(false, false);
    check(!state.settings.edgeRevealActive() && !state.hoverOpened, "Fixed mode enabled edge reveal");
    check(std::none_of(state.settingsControls.begin(), state.settingsControls.end(), [](HWND control) {
        return ui::text(control) == L"边缘悬停唤起";
    }), "Fixed mode exposed edge-only controls");
    for (int position = 0; position < 9; ++position) {
        state.settings.fixedPosition = position;
        state.resizePanel();
        RECT before, after;
        GetWindowRect(state.window, &before);
        POINT center{(before.left + before.right) / 2, (before.top + before.bottom) / 2};
        auto area = monitorAt(center).rcWork;
        const auto &anchor = reveal::anchors[position];
        check(before.left == static_cast<LONG>(reveal::origin(area.left, area.right, before.right - before.left, anchor[0])) &&
              before.top == static_cast<LONG>(reveal::origin(area.top, area.bottom, before.bottom - before.top, anchor[1])),
              "Fixed window did not align to selected anchor");
        state.show(true);
        state.hover();
        GetWindowRect(state.window, &after);
        check(EqualRect(&before, &after) && !state.hoverOpened, "Edge event moved a fixed panel");
    }
    state.buildSettings();
    shot(L"settings-fixed.png");
    state.settings.displayMode = reveal::DisplayMode::Edge;
    state.settings.topReveal = false;
    state.fixedMonitor = nullptr;
    state.optionsChanged();
    state.inSettings = false;
    state.layout();
    Entry victim = state.entries.front();
    state.erase(victim);
    check(state.entries.size() == 2, "First delete click removed data");
    state.erase(victim);
    check(state.entries.size() == 1, "Second delete click failed");
    // Large histories/notes must not exhaust USER window handles; only nearby cards are realized.
    for (int i = 0; i < 250; ++i) {
        char *created = cbn_create_note(state.core, "virtualization fixture");
        check(created != nullptr, "Fixture creation failed");
        cbn_free_string(created);
    }
    state.loadEntries();
    size_t realized = 0;
    for (const auto &card : state.cards)
        if (card->window)
            ++realized;
    check(realized < 30 && state.cards.size() == 251, "List did not virtualize native controls");
    state.scroll = state.total;
    state.layoutCards();
    check(state.cards.back()->window != nullptr, "Cannot scroll to last note");
    check(cbn_add_clipboard_text(state.core, u8"常用信息：中文😀", nullptr) == CbnSuccess,
          "Favorite text fixture failed");
    state.setHistory(true);
    check(state.entries.size() == 1 && !state.entries[0].favorite, "History fixture not loaded");
    const std::string favoriteID = state.entries[0].id;
    check(state.cards[0]->favoriteButton != nullptr, "History card lacks a favorite button");
    ui::command(reinterpret_cast<LPARAM>(state.cards[0]->favoriteButton));
    check(state.entries.empty() && state.cards.empty(), "Favorite remained in All");
    SetWindowTextW(state.search, L"常用信息");
    check(state.entries.empty(), "Searching All revealed a favorite");
    SetWindowTextW(state.search, L"");
    check(cbn_add_clipboard_text(state.core, "ordinary history", nullptr) == CbnSuccess,
          "Ordinary history fixture failed");
    state.invalidateHistoryCache();
    ui::command(reinterpret_cast<LPARAM>(state.favoriteHistory));
    check(state.favoritesOnly && state.entries.size() == 1 && state.entries[0].id == favoriteID,
          "Favorite scope includes ordinary history");
    check(state.entries[0].favorite && ui::buttons[state.cards[0]->favoriteButton].selected,
          "Favorite button failed to persist and display state");
    const Card *cachedFavorite = state.cards[0].get();
    for (int i = 0; i < 10; ++i) {
        ui::command(reinterpret_cast<LPARAM>(state.allHistory));
        check(state.entries.size() == 1 && !state.entries.front().favorite, "Cached All contains stale entries");
        ui::command(reinterpret_cast<LPARAM>(state.favoriteHistory));
        check(state.cards[0].get() == cachedFavorite, "Scope switch discarded cached card measurements");
    }
    HWND retainedWindow = state.cards[0]->window;
    state.loadEntries();
    check(state.cards[0]->window == retainedWindow, "Unchanged refresh rebuilt native controls");
    check(state.cards.front()->entry.payload == state.entries.front().payload, "Refresh retained duplicate payloads");
    SetWindowTextW(state.search, L"missing");
    check(state.entries.empty(), "Favorite search ignored query");
    SetWindowTextW(state.search, L"");
    check(state.entries.size() == 1, "Clearing favorite search lost entries");
    check(cbn_clear_history(state.core) == CbnSuccess, "Clear history failed");
    state.loadEntries();
    check(state.entries.size() == 1 && state.entries[0].favorite, "Clearing history deleted favorite");
    shot(L"clipboard-favorites.png");
    ui::command(reinterpret_cast<LPARAM>(state.cards[0]->favoriteButton));
    check(state.entries.empty(), "Unfavorite left an entry in favorites scope");
    ui::command(reinterpret_cast<LPARAM>(state.allHistory));
    check(!state.favoritesOnly && state.entries.size() == 1 && !state.entries[0].favorite,
          "Unfavorite removed the underlying history");
    ShowWindow(state.window, SW_HIDE);
    check(cbn_clear_history(state.core) == CbnSuccess, "Hidden refresh fixture failed");
    state.invalidateHistoryCache();
    state.show(false, false);
    check(state.entries.empty(), "Reopening a dirty scope displayed stale records");
    for (const char *body : {"quick one", "quick two", "quick three"})
        check(cbn_add_clipboard_text(state.core, body, nullptr) == CbnSuccess, "Quick selection fixture failed");
    check(!state.quick, "Unexpected quick panel before first use");
    state.openQuick();
    check(state.quickEntries.size() == 3, "Quick list omitted entries");
    const HWND firstQuick = state.quick;
    ShowWindow(state.quick, SW_HIDE);
    check(state.quickEntries.empty(), "Hidden quick panel kept large payloads");
    state.openQuick();
    check(state.quick == firstQuick && state.quickEntries.size() == 3, "Quick panel was not reused");
    const auto selectedID = state.quickEntries[1].id;
    SendMessageW(state.quickList, LB_SETCURSEL, 1, 0);
    SendMessageW(state.quick, WM_COMMAND, MAKEWPARAM(GetDlgCtrlID(state.quickList), LBN_SELCHANGE),
                 reinterpret_cast<LPARAM>(state.quickList));
    check(IsWindowVisible(state.quick), "Browsing quick results triggered a paste");
    check(cbn_delete_history_entry(state.core, state.quickEntries.front().id.c_str()) == CbnSuccess,
          "Quick deletion fixture failed");
    state.loadQuick();
    check(SendMessageW(state.quickList, LB_GETCURSEL, 0, 0) == 0 && state.quickEntries.front().id == selectedID,
          "Deleting a preceding quick row changed the selected record");
    SendMessageW(state.quickList, LB_SETCURSEL, 1, 0);
    SetWindowTextW(state.quickSearch, L"quick");
    check(SendMessageW(state.quickList, LB_GETCURSEL, 0, 0) == 0, "New searches must select their first match");
    void *activeCore = state.core;
    state.core = nullptr;
    state.loadQuick();
    state.core = activeCore;
    check(state.quickEntries.empty() && !IsWindowEnabled(state.quickPaste) && IsWindowVisible(state.quickEmpty) &&
          ui::text(state.quickEmpty).find(L"读取失败") != std::wstring::npos, "Failed quick query kept old results");
    ShowWindow(state.quick, SW_HIDE);
    testCaptureUI(state, output);
    std::cout << "Native UI state tests passed; screenshots: " << output.u8string() << std::endl;
}

} // namespace
int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    int argc = 0;
    LPWSTR *argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool testing = argv && argc > 1 && std::wstring(argv[1]) == L"--ui-test";
    std::filesystem::path testOutput = argv && argc > 2 ? argv[2] : L"ui-snapshots";
    if (argv)
        LocalFree(argv);
    ui::instance = instance;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HANDLE mutex = CreateMutexW(nullptr, FALSE, testing ? nullptr : L"Local\\ClipboardNotes.Windows");
    if (!mutex)
        return 1;
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        HWND window = FindWindowW(L"ClipboardNotes.Panel", nullptr);
        if (window)
            PostMessageW(window, Rebuild, 0, 0);
        CloseHandle(mutex);
        return 0;
    }
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    Gdiplus::GdiplusStartupInput input;
    ULONG_PTR gdiplus = 0;
    Gdiplus::GdiplusStartup(&gdiplus, &input, nullptr);
    HMODULE richEdit = LoadLibraryW(L"Msftedit.dll");
    INITCOMMONCONTROLSEX common{sizeof(common), ICC_STANDARD_CLASSES | ICC_UPDOWN_CLASS};
    InitCommonControlsEx(&common);
    int result = 0;
    try {
        if (!richEdit || !gdiplus)
            throw std::runtime_error("Native UI runtime unavailable");
        App state;
        app = &state;
        state.testing = testing;
        if (!testing)
            state.settings.load();
        else {
            state.settings.clipboard = true;
            state.settings.paused = true;
            state.settings.shortcut = false;
            state.settings.topReveal = false;
        }
        ui::themeIndex = state.settings.theme;
        ui::detectAppearance();
        state.core = testing ? cbn_init(":memory:") :
            cbn_init_managed(ui::utf8(defaultDatabasePath().wstring()).c_str());
        if (!state.core)
            throw std::runtime_error("Database unavailable");
        state.create();
        if (!testing) {
            updates::start(state.window, executablePath(), state.settings.updateChecks);
            SetTimer(state.window, UpdateTimer, 60 * 60 * 1000, nullptr);
        }
        if (testing) {
            runUITest(state, testOutput);
            state.closing = true;
            DestroyWindow(state.window);
        }
        MSG message{};
        int received;
        while ((received = GetMessageW(&message, nullptr, 0, 0)) > 0) {
            try {
                HWND root = GetAncestor(message.hwnd, GA_ROOT);
                bool key = message.message == WM_KEYDOWN || message.message == WM_SYSKEYDOWN;
                if (!state.armedID.empty() &&
                    (key || message.message == WM_LBUTTONDOWN || message.message == WM_RBUTTONDOWN)) {
                    bool deleteActivation = false;
                    for (const auto &card : state.cards)
                        if (card->entry.id == state.armedID && message.hwnd == card->deleteButton &&
                            (message.message == WM_LBUTTONDOWN || (key && message.wParam == VK_SPACE)))
                            deleteActivation = true;
                    if (!deleteActivation) {
                        state.armedID.clear();
                        InvalidateRect(state.window, nullptr, FALSE);
                        for (auto &card : state.cards) {
                            if (!card->window)
                                continue;
                            ui::buttons[card->deleteButton].danger = false;
                            InvalidateRect(card->window, nullptr, FALSE);
                            InvalidateRect(card->deleteButton, nullptr, FALSE);
                        }
                    }
                }
                if (state.recording && GetFocus() != state.recording->recorder)
                    state.stopRecording();
                if (key && state.recording) {
                    UINT code = static_cast<UINT>(message.wParam);
                    if (code == VK_ESCAPE && state.recording == &state.shortcuts[App::QuickKey]) {
                        state.stopRecording();
                        continue;
                    }
                    if (code == VK_SHIFT || code == VK_CONTROL || code == VK_MENU || code == VK_LWIN ||
                        code == VK_RWIN)
                        continue;
                    state.stopRecording(code, capture_keys::modifiers());
                    continue;
                }
                if (key && state.shots.editor && message.hwnd == state.shots.editor) {
                    if ((message.wParam == VK_RETURN || message.wParam == VK_ESCAPE) && !composing(message.hwnd)) {
                        state.shots.endText(message.wParam == VK_ESCAPE);
                        SetFocus(state.shots.window);
                    } else {
                        TranslateMessage(&message);
                        DispatchMessageW(&message);
                    }
                    continue;
                }
                if (key && !composing(message.hwnd)) {
                    bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                    bool alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                    if (state.commitSettingsEnter(message, false, ctrl, alt))
                        continue;
                    if (root && (root == state.shots.window || state.shots.pins.images.count(root))) {
                        try {
                            const auto code = static_cast<UINT>(message.wParam);
                            const auto mods = capture_keys::modifiers();
                            if (state.shots.keyboard(root, code, mods, (message.lParam & (1L << 30)) != 0)) continue;
                        } catch (const std::exception &e) {
                            MessageBoxW(root, ui::wide(e.what()).c_str(), L"截图", MB_ICONWARNING);
                            continue;
                        }
                        // Never let dialog defaults reintroduce disabled Enter, Space or Esc actions.
                        if (message.wParam != VK_TAB) {
                            if (message.wParam == VK_ESCAPE || message.wParam == VK_RETURN ||
                                message.wParam == VK_SPACE) continue;
                            DispatchMessageW(&message);
                            continue;
                        }
                    }
                    if (message.wParam == VK_ESCAPE) {
                        if (state.dragging) {
                            ReleaseCapture();
                            continue;
                        }
                        SendMessageW(root, WM_CLOSE, 0, 0);
                        continue;
                    }
                    if (message.hwnd == state.shots.ocr.editor && root && ctrl && !alt &&
                        (message.wParam == 'C' || message.wParam == VK_INSERT)) {
                        SendMessageW(message.hwnd, WM_COPY, 0, 0);
                        continue;
                    }
                    if (root == state.window && ctrl && message.wParam == VK_RETURN && IsWindowVisible(state.editor)) {
                        state.saveEdit();
                        continue;
                    }
                    if (root == state.window && ctrl && message.wParam == 'N') {
                        if (state.history)
                            state.setHistory(false);
                        state.beginEdit();
                        continue;
                    }
                    if (root == state.window && ctrl && message.wParam == 'F' && IsWindowVisible(state.search)) {
                        SetFocus(state.search);
                        continue;
                    }
                    if (root == state.quick && message.wParam == VK_RETURN && !ctrl && !alt &&
                        (message.hwnd == state.quickExpand || message.hwnd == state.quickPaste)) {
                        SendMessageW(message.hwnd, BM_CLICK, 0, 0);
                        continue;
                    }
                    if (message.hwnd == state.quickSearch || message.hwnd == state.quickList) {
                        int row = static_cast<int>(SendMessageW(state.quickList, LB_GETCURSEL, 0, 0));
                        if (message.hwnd == state.quickSearch && !ctrl && !alt &&
                            (message.wParam == VK_UP || message.wParam == VK_DOWN)) {
                            int count = static_cast<int>(state.quickEntries.size());
                            if (count > 0)
                                SendMessageW(state.quickList, LB_SETCURSEL,
                                             std::clamp(row + (message.wParam == VK_UP ? -1 : 1), 0, count - 1), 0);
                            continue;
                        }
                        if (!ctrl && !alt && message.wParam == VK_RETURN) {
                            state.pasteQuick(true);
                            continue;
                        }
                        if (ctrl && !alt && message.wParam == 'C') {
                            state.pasteQuick(false);
                            continue;
                        }
                        if (ctrl && !alt && message.wParam == VK_BACK && row >= 0 && row < static_cast<int>(state.quickEntries.size())) {
                            if (cbn_delete_history_entry(state.core, state.quickEntries[row].id.c_str()) == CbnSuccess) {
                                state.invalidateHistoryCache();
                                state.loadQuick();
                                if (state.history && !state.inSettings && IsWindowVisible(state.window))
                                    state.loadEntries();
                            } else {
                                SetWindowTextW(state.quickStatus, L"删除失败，请重试");
                            }
                            continue;
                        }
                    }
                }
                if (!IsDialogMessageW(root, &message)) {
                    TranslateMessage(&message);
                    DispatchMessageW(&message);
                } else if (key && message.wParam == VK_TAB) {
                    HWND focus = GetFocus();
                    HWND container = IsChild(state.settingsView, focus)
                                         ? state.settingsView
                                         : (IsChild(state.view, focus) ? state.view : nullptr);
                    if (container) {
                        RECT item, visible;
                        GetWindowRect(focus, &item);
                        GetWindowRect(container, &visible);
                        int delta = item.top < visible.top
                                        ? item.top - visible.top
                                        : (item.bottom > visible.bottom ? item.bottom - visible.bottom : 0);
                        if (delta) {
                            int dip = MulDiv(delta, 96, GetDpiForWindow(container));
                            if (container == state.settingsView) {
                                state.settingsScroll += dip;
                                state.layoutSettings();
                            } else {
                                state.scroll += dip;
                                state.layoutCards();
                            }
                        }
                    }
                }
            } catch (...) {
                state.setStatus(L"操作失败，草稿已保留，请重试");
            }
        }
        if (received == -1)
            result = 1;
    } catch (const std::exception &error) {
        if (testing)
            std::cerr << error.what() << std::endl;
        else
            MessageBoxW(nullptr, L"便签无法启动或运行。请检查存储目录权限和磁盘空间；如使用外置盘，请连接后重新启动。便携版需放在可写目录（例如用户文档目录），请勿放在 Program Files 等受保护目录。", L"便签",
                        MB_OK | MB_ICONERROR);
        result = 1;
    } catch (...) {
        if (!testing)
            MessageBoxW(nullptr, L"便签运行失败。", L"便签", MB_OK | MB_ICONERROR);
        result = 1;
    }
    app = nullptr;
    for (auto [key, font] : ui::fonts) {
        (void)key;
        DeleteObject(font);
    }
    for (auto [key, brush] : brushes) {
        (void)key;
        DeleteObject(brush);
    }
    if (richEdit)
        FreeLibrary(richEdit);
    if (gdiplus)
        Gdiplus::GdiplusShutdown(gdiplus);
    if (SUCCEEDED(com))
        CoUninitialize();
    CloseHandle(mutex);
    return result;
}
