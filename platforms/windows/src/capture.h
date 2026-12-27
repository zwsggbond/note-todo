#pragma once
#include "capture_pin.h"
#include "capture_text.h"
#include "capture_annotation.h"

namespace screen {
enum class Mode { Area, Window, Full, Text, Long, Pin };

// Snapshot the hit-test order before showing our overlay. DWM frame bounds
// omit the invisible resize margins of desktop windows.
inline BOOL CALLBACK collectWindow(HWND w, LPARAM context) {
    if (!IsWindowVisible(w) || IsIconic(w) || w == GetShellWindow()) return TRUE;
    DWORD cloaked = 0;
    DwmGetWindowAttribute(w, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
    if (cloaked || (GetWindowLongPtrW(w, GWL_EXSTYLE) & WS_EX_TRANSPARENT)) return TRUE;
    RECT bounds{};
    if (FAILED(DwmGetWindowAttribute(w, DWMWA_EXTENDED_FRAME_BOUNDS, &bounds, sizeof(bounds))) &&
        !GetWindowRect(w, &bounds)) return TRUE;
    if (IsRectEmpty(&bounds)) return TRUE;
    try {
        reinterpret_cast<std::vector<RECT> *>(context)->push_back(bounds);
    } catch (...) { return FALSE; }
    return TRUE;
}

struct Studio {
    enum class Stage { Selecting, Selected, Scrolling, Review };
    static constexpr UINT_PTR ScrollTimer = 1;
    HWND window = nullptr;
    Recognition ocr;
    CaptureText words;
    Pins pins;
    Stage stage = Stage::Selecting;
    double reviewScale = 1;
    int reviewOffset = 0, reviewX = 0;
    Annotations marks;
    HWND editingPin = nullptr, editor = nullptr, inkButton = nullptr;
    std::function<void(bool)> editingText;
    size_t toolCount = 0;
    HWND redoButton = nullptr;
    std::vector<HWND> styles;
    RECT anchoredImage{}, canvasRect{};
    bool anchored() const { return stage == Stage::Review && !IsRectEmpty(&anchoredImage); }
    Mode mode = Mode::Area;
    RECT monitor{}, work{}, selected{}, source{}, toolbar{};
    std::vector<RECT> windows;
    std::vector<HWND> buttons;
    Image image, shade;
    POINT anchor{};
    RECT initial{};
    int grip = HTNOWHERE;
    bool dragging = false, paused = false, manual = false, modal = false;
    HWND pauseButton = nullptr, undoButton = nullptr;
    HWND pinButton = nullptr, textButton = nullptr, saveButton = nullptr;
    std::wstring status;

    void init(HWND owner, std::function<bool(const std::wstring &)> draft) {
        ui::registerClass(L"ClipboardNotes.Capture", proc);
        ui::registerClass(L"ClipboardNotes.Recognition", Recognition::proc);
        ui::registerClass(L"ClipboardNotes.Pin", Pins::proc, false);
        ocr.owner = owner;
        ocr.newDraft = std::move(draft);
        pins.ocr = &ocr;
        pins.annotate = [this](HWND pin) { editPin(pin); };
    }
    bool active() const { return window || editingPin; }
    void shutdown() {
        editingPin = nullptr;
        if (window) DestroyWindow(window);
        pins.clear();
        ocr.shutdown();
    }
    void cleanup() {
        ocr.cancelSelection();
        words = {};
        const auto previousPin = editingPin;
        if (editor && editingText) editingText(false);
        editor = editingPin = inkButton = nullptr;
        marks = {};
        styles.clear();
        anchoredImage = canvasRect = {};
        redoButton = nullptr;
        window = pauseButton = undoButton = nullptr;
        pinButton = textButton = saveButton = nullptr;
        buttons.clear();
        windows.clear();
        shade.reset();
        image.reset();
        dragging = modal = manual = paused = false;
        if (previousPin && IsWindow(previousPin)) {
            ShowWindow(previousPin, SW_SHOWNOACTIVATE);
            SetForegroundWindow(previousPin);
        }
    }
    RECT local() const { return {0, 0, width(monitor), height(monitor)}; }
    RECT physical() const {
        RECT r = selected;
        OffsetRect(&r, monitor.left, monitor.top);
        return r;
    }
    RECT windowAt(POINT pt) const {
        for (RECT r : windows) {
            OffsetRect(&r, -monitor.left, -monitor.top);
            if (PtInRect(&r, pt)) {
                RECT clipped{}, bounds = local();
                IntersectRect(&clipped, &r, &bounds);
                return clipped;
            }
        }
        return {};
    }
    void createWindow(RECT r) {
        window = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_CONTROLPARENT,
                                 L"ClipboardNotes.Capture", L"截图 · note-todo", WS_POPUP | WS_CLIPCHILDREN,
                                 r.left, r.top, width(r), height(r), nullptr, nullptr, ui::instance, this);
        if (!window) throw std::runtime_error(u8"无法创建截图窗口。");
    }
    void editPin(HWND pin) {
        if (active()) {
            if (window) SetForegroundWindow(window);
            return;
        }
        MONITORINFO info{sizeof(info), {}, {}, 0};
        if (!GetMonitorInfoW(MonitorFromWindow(pin, MONITOR_DEFAULTTONEAREST), &info))
            throw std::runtime_error(u8"找不到贴图所在的显示器。");
        monitor = info.rcMonitor;
        work = info.rcWork;
        try {
            const auto &state = pins.images.at(pin);
            image = state.original ? state.original : state.image;
            marks = state.history;
            GetWindowRect(pin, &source);
            editingPin = pin;
            ShowWindow(pin, SW_HIDE);
            createWindow(work);
            review(true);
            ShowWindow(window, SW_SHOW);
            SetForegroundWindow(window);
            SetFocus(window);
        } catch (...) {
            if (window) DestroyWindow(window);
            else cleanup();
            throw;
        }
    }
    void begin(Mode requested) {
        if (active()) {
            if (window) SetForegroundWindow(window);
            return;
        }
        if (requested == Mode::Text && !ocr.available()) return;
        POINT pt{};
        GetCursorPos(&pt);
        MONITORINFO info{sizeof(info), {}, {}, 0};
        if (!GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &info))
            throw std::runtime_error(u8"找不到当前显示器。");
        monitor = info.rcMonitor;
        work = info.rcWork;
        try {
            // Snapshot all visible windows, including our panels and pins,
            // before creating the capture UI.
            DwmFlush();
            EnumWindows(collectWindow, reinterpret_cast<LPARAM>(&windows));
            image = Frame::grab(monitor);
            createWindow(monitor);
            choose(requested);
            ShowWindow(window, SW_SHOW);
            SetForegroundWindow(window);
            SetFocus(window);
        } catch (...) {
            if (window) DestroyWindow(window);
            else cleanup();
            throw;
        }
    }
    void message(std::wstring text) {
        if (stage == Stage::Scrolling && text == status) return;
        status = std::move(text);
        InvalidateRect(window, nullptr, FALSE);
    }
    void choose(Mode requested) {
        mode = requested;
        stage = Stage::Selecting;
        selected = {};
        if (mode == Mode::Full) {
            selected = local();
            accept();
            return;
        }
        if (mode == Mode::Window) {
            POINT pt{};
            GetCursorPos(&pt);
            ScreenToClient(window, &pt);
            selected = windowAt(pt);
        }
        std::wstring prompt = mode == Mode::Window ? L"单击选择窗口"
                           : mode == Mode::Text ? L"框选后提取文字"
                           : mode == Mode::Long ? L"框选后开始长截图"
                           : mode == Mode::Pin ? L"框选后贴到桌面" : L"拖动框选或单击窗口";
        message(prompt + capture_keys::hint(*pins.keys, capture_keys::Full) +
                capture_keys::hint(*pins.keys, capture_keys::Close));
        controls();
    }
    Image selection() {
        if (stage == Stage::Review) {
            endText();
            return marks.output(image);
        }
        if (fullSelection()) return image;
        return image->crop(selected);
    }
    bool fullSelection() const {
        RECT bounds = local();
        return EqualRect(&selected, &bounds);
    }
    // Hit-test the same eight points that paint() displays. Use the original
    // rectangle throughout a drag, including if an edge crosses its opposite.
    template<class Visit> void handles(Visit visit) const {
        const LONG x = (selected.left + selected.right) / 2, y = (selected.top + selected.bottom) / 2;
        visit(HTTOPLEFT, selected.left, selected.top);
        visit(HTTOPRIGHT, selected.right, selected.top);
        visit(HTBOTTOMLEFT, selected.left, selected.bottom);
        visit(HTBOTTOMRIGHT, selected.right, selected.bottom);
        visit(HTTOP, x, selected.top);
        visit(HTBOTTOM, x, selected.bottom);
        visit(HTLEFT, selected.left, y);
        visit(HTRIGHT, selected.right, y);
    }
    int hit(POINT pt) const {
        if (stage != Stage::Selected || fullSelection()) return HTNOWHERE;
        int result = HTNOWHERE;
        const auto radius = ui::px(window, 6);
        handles([&](int edge, LONG x, LONG y) {
            if (!result && std::abs(pt.x - x) <= radius && std::abs(pt.y - y) <= radius) result = edge;
        });
        return result ? result : PtInRect(&selected, pt) ? HTCAPTION : HTNOWHERE;
    }
    RECT dragged(POINT pt) const {
        const LONG dx = pt.x - anchor.x, dy = pt.y - anchor.y;
        auto r = initial;
        if (grip == HTNOWHERE) return region(anchor, pt, local());
        if (grip == HTCAPTION) {
            OffsetRect(&r, std::clamp(dx, -r.left, local().right - r.right),
                       std::clamp(dy, -r.top, local().bottom - r.bottom));
            return r;
        }
        if (grip == HTLEFT || grip == HTTOPLEFT || grip == HTBOTTOMLEFT) r.left += dx;
        if (grip == HTRIGHT || grip == HTTOPRIGHT || grip == HTBOTTOMRIGHT) r.right += dx;
        if (grip == HTTOP || grip == HTTOPLEFT || grip == HTTOPRIGHT) r.top += dy;
        if (grip == HTBOTTOM || grip == HTBOTTOMLEFT || grip == HTBOTTOMRIGHT) r.bottom += dy;
        return region({r.left, r.top}, {r.right, r.bottom}, local());
    }
    void accept() {
        if (IsRectEmpty(&selected)) return;
        const bool adjusting = stage == Stage::Selected;
        stage = Stage::Selected;
        source = physical();
        if (mode == Mode::Pin) {
            // Direct pinning needs no intermediate toolbar or tooltips.
            try { pinSelection(); }
            catch (...) { controls(); throw; }
            return;
        }
        message(std::to_wstring(width(selected)) + L" × " + std::to_wstring(height(selected)) +
                L" 像素 · 可拖动边框" + capture_keys::hint(*pins.keys, capture_keys::Copy));
        if (adjusting) {
            // Reposition the hidden toolbar without recreating its windows.
            layout();
            for (auto button : buttons) ShowWindow(button, SW_SHOWNOACTIVATE);
            SetFocus(window);
        } else controls();
        if (mode == Mode::Long) scroll();
        else if (mode == Mode::Text && extract()) DestroyWindow(window);
    }
    bool extract() {
        if (ocr.window) {
            message(L"已有识别结果，请先退出截图并处理上次结果");
            return false;
        }
        return ocr.recognize(selection());
    }
    void pinSelection() {
        shade.reset();
        auto output = selection();
        const bool keep = !marks.marks.empty() || !marks.future.empty();
        const size_t extra = keep && output != image ? image->size() : 0;
        pins.checkCapacity(output->size() + extra, editingPin);
        const auto target = editingPin ? editingPin : pins.add(output, source, monitor);
        auto &state = pins.images.at(target);
        state.image = output;
        state.original = keep ? image : nullptr;
        marks.tiles.clear();
        marks.tool = Annotations::Write;
        marks.color = 0;
        marks.otherColor = 4;
        marks.weight = 1;
        state.history = keep ? std::move(marks) : Annotations{};
        InvalidateRect(target, nullptr, FALSE);
        DestroyWindow(window);
    }
    RECT textArea() { return stage == Stage::Review ? reviewTarget() : selected; }
    RECT textClip() const { return stage == Stage::Review ? viewport() : selected; }

    void selectText() {
        if (ocr.window || ocr.worker.valid()) return message(L"识别任务尚未结束，请稍后重试");
        auto frame = stage == Stage::Selected ? image : selection();
        const RECT crop = stage == Stage::Selected ? selected : RECT{0, 0, frame->w, frame->h};
        if (!ocr.start([frame = std::move(frame)] { return frame; }, [this](Recognition::Output &&output) {
            words.load(std::move(output));
            const bool ready = words.page || !words.unlocated.empty();
            EnableWindow(words.copy, ready);
            EnableWindow(textButton, ready);
            message(words.page ? L"拖选文字后复制" : ready ? L"无法定位，可复制全部文字" : L"未能识别文字，请返回重新框选");
        }, crop)) return;
        words.active = true;
        words.w = width(crop);
        words.h = height(crop);
        message(L"正在本机识别…");
        controls();
    }
    void leaveText() {
        ocr.cancelSelection();
        if (words.dragging) ReleaseCapture();
        words = {};
        if (stage == Stage::Review) toolHint();
        else message(L"可拖动边框调整截图");
        controls();
    }
    void copyWords() {
        auto value = words.text(words.selected);
        if (!value.empty()) message(ocr.copyText(window, value) ? L"已复制文字" : L"复制失败，请重试");
    }
    void showWords() {
        auto value = words.text(false);
        if (value.empty()) return;
        DestroyWindow(window);
        ocr.open();
        ocr.result(value);
    }
    void outputs() {
        pinButton = add(capture_keys::Pin, editingPin ? L"应用" : L"贴图", [this] { pinSelection(); }, editingPin != nullptr);
        add(capture_keys::Count, L"原图选字", [this] { selectText(); });
        textButton = add(capture_keys::Text, L"提取文字", [this] {
            if (extract()) DestroyWindow(window);
        });
        saveButton = add(capture_keys::Save, L"保存", [this] {
            modal = true;
            std::wstring path;
            try { path = imagePath(window, true); }
            catch (...) { modal = false; throw; }
            modal = false;
            if (!window || path.empty()) return;
            if (!selection()->save(path)) throw std::runtime_error(u8"无法保存 PNG，请检查文件路径和可用空间。");
            DestroyWindow(window);
        });
        add(capture_keys::Copy, L"复制", [this] { copy(); }, !editingPin);
    }
    void copy() {
        if (!pins.copyImage(window, *selection())) throw std::runtime_error(u8"剪贴板正忙，请重试。");
        DestroyWindow(window);
    }
    HWND add(int slot, const wchar_t *label, std::function<void()> action, bool primary = false) {
        // A separate tooltip HWND could be included in live scroll samples.
        std::wstring tip;
        if (slot != capture_keys::Count && stage != Stage::Scrolling) {
            auto key = capture_keys::names(*pins.keys, slot);
            if (!key.empty()) tip = std::wstring(label) + L"  " + key;
        }
        auto button = ui::button(window, label, std::move(action), ui::Icon::None, primary, std::move(tip));
        buttons.push_back(button);
        return button;
    }
    void endText(bool cancel = false) {
        if (!editor) return;
        HWND field = editor;
        editor = nullptr;
        if (editingText) editingText(false);
        if (!cancel && marks.pending) marks.pending->text = ui::text(field);
        DestroyWindow(field);
        if (cancel) marks.pending.reset();
        else marks.commit();
        refreshHistory();
        InvalidateRect(window, nullptr, FALSE);
    }
    void refreshHistory() {
        if (undoButton) EnableWindow(undoButton, !marks.marks.empty());
        if (redoButton) EnableWindow(redoButton, !marks.future.empty());
    }
    void undoMark(bool redo = false) {
        endText();
        marks.undo(redo);
        refreshHistory();
        InvalidateRect(window, nullptr, FALSE);
    }
    void chooseInk() {
        HMENU menu = CreatePopupMenu();
        for (int i = 0; i < int(std::size(Annotations::colors)); ++i)
            AppendMenuW(menu, MF_STRING | (marks.color == i ? MF_CHECKED : 0), i + 1, Annotations::colors[i]);
        RECT r{};
        GetWindowRect(inkButton, &r);
        int id = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_BOTTOMALIGN, r.left, r.top, 0, window, nullptr);
        DestroyMenu(menu);
        if (!id || !window) return;
        marks.color = id - 1;
        toolHint();
    }
    void toolHint() {
        if (!marks.active) {
            message(L"截图预览 · " + std::to_wstring(image->w) + L" × " + std::to_wstring(image->h) +
                    capture_keys::hint(*pins.keys, capture_keys::ZoomIn) + capture_keys::hint(*pins.keys, capture_keys::Fit));
            return;
        }
        for (int i = 0; i < int(std::size(Annotations::labels)); ++i)
            ui::setSelected(buttons[i], i == marks.tool);
        for (auto style : styles) InvalidateRect(style, nullptr, FALSE);
        SetWindowTextW(inkButton, Annotations::colors[marks.color]);
        if (marks.tool == Annotations::Write) message(L"单击图片输入文字，回车确认，Esc 取消输入");
        else if (marks.tool == Annotations::Number) message(L"单击图片添加连续序号");
        else {
            const bool stamp = marks.tool == Annotations::Tick || marks.tool == Annotations::Cross;
            message(std::wstring(stamp ? L"单击图片添加" : L"在图片上拖动绘制") + Annotations::labels[marks.tool]);
        }
    }
    void selectTool(Annotations::Tool tool) {
        if ((marks.tool == Annotations::Marker) != (tool == Annotations::Marker))
            std::swap(marks.color, marks.otherColor);
        marks.tool = tool;
        if (!marks.active) {
            marks.active = true;
            controls();
        } else toolHint();
    }
    static constexpr float weights[] = {.65f, 1.f, 1.65f};
    void annotationControls() {
        using A = Annotations;
        for (int i = 0; i < int(std::size(A::labels)); ++i) {
            const int slot = i == A::Pencil ? capture_keys::Pencil : i == A::Marker ? capture_keys::Marker :
                             i == A::Mosaic ? capture_keys::Mosaic : capture_keys::Count;
            add(slot, A::labels[i], [this, i] { selectTool(static_cast<A::Tool>(i)); });
        }
        toolCount = buttons.size();
        for (int i = 0; i < int(std::size(A::colors)); ++i)
            styles.push_back(add(capture_keys::Count, A::colors[i], [this, i] { marks.color = i; toolHint(); }));
        const wchar_t *sizes[] = {L"细", L"中", L"粗"};
        for (int i = 0; i < 3; ++i)
            styles.push_back(add(capture_keys::Count, sizes[i], [this, i] { marks.weight = weights[i]; toolHint(); }));
        inkButton = add(capture_keys::Count, Annotations::colors[marks.color], [this] { chooseInk(); });
        undoButton = add(capture_keys::Undo, L"撤回", [this] { undoMark(); });
        redoButton = add(capture_keys::Redo, L"重做", [this] { undoMark(true); });
        refreshHistory();
    }
    // Local to the capture tools. Native high-contrast colors still take precedence.
    static uint32_t surface() { return ui::highContrast ? ui::palette().background : 0xfbfcff; }
    static uint32_t inkColor() { return ui::highContrast ? ui::textColor() : 0x29364a; }
    static uint32_t primaryColor() { return ui::highContrast ? ui::palette().accent : 0x1b5ecf; }

    void drawAction(DRAWITEMSTRUCT *item) const {
        if (ui::highContrast) { ui::drawButton(item); return; }
        const auto found = ui::buttons.find(item->hwndItem);
        if (found == ui::buttons.end()) return;
        const auto &action = found->second;
        auto rect = item->rcItem;
        const bool disabled = (item->itemState & ODS_DISABLED) != 0;
        const bool pressed = (item->itemState & ODS_SELECTED) != 0;
        const bool primary = !disabled && action.primary;
        const auto color = disabled ? 0x8993a1u : primary ? 0xffffffu :
                           action.selected || action.hover ? primaryColor() : inkColor();
        ui::background(item->hDC, rect, surface());
        if (!disabled && (primary || action.selected || action.hover || pressed)) {
            Gdiplus::Graphics g(item->hDC);
            g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
            const auto fill = primary ? ui::blend(primaryColor(), 0, pressed ? .23f : action.hoverAmount * .10f) :
                              action.selected || pressed ? 0xdeebffu : 0xebf1fcu;
            ui::round(g, {.5f, .5f, width(rect) - 1.f, height(rect) - 1.f}, float(ui::px(window, 7)),
                      fill, 0xa9c6f7, action.selected ? 1.f : 0.f);
        }
        auto title = ui::text(item->hwndItem);
        if (item->hwndItem == textButton && width(rect) < ui::px(window, 58)) title = L"识字";
        const int size = width(rect) < ui::px(window, 44) ? 12 : 13;
        ui::label(item->hDC, item->hwndItem, title, rect, size, color,
                  DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS, primary);
        if (item->itemState & ODS_FOCUS) {
            const int inset = ui::px(window, 3);
            InflateRect(&rect, -inset, -inset);
            DrawFocusRect(item->hDC, &rect);
        }
    }
    void drawControl(DRAWITEMSTRUCT *item) {
        const auto it = std::find(styles.begin(), styles.end(), item->hwndItem);
        if (it == styles.end()) { drawAction(item); return; }
        const int i = int(it - styles.begin()), n = int(std::size(Annotations::colors));
        const bool ink = i < n;
        const bool selected = ink ? i == marks.color : marks.weight == weights[i - n];
        const auto rect = item->rcItem;
        ui::background(item->hDC, rect, surface());
        Gdiplus::Graphics g(item->hDC);
        g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
        const auto size = float(std::min(width(rect), height(rect)));
        const float x = width(rect) / 2.f, y = height(rect) / 2.f;
        const auto diameter = size * (ink ? .55f : .25f * weights[i - n]);
        Gdiplus::SolidBrush fill(ui::color(ink ? Annotations::palette[i] : inkColor()));
        g.FillEllipse(&fill, x - diameter / 2, y - diameter / 2, diameter, diameter);
        if (ink) {
            Gdiplus::Pen border(ui::color(inkColor(), 55));
            g.DrawEllipse(&border, x - diameter / 2, y - diameter / 2, diameter, diameter);
        }
        if (selected || (item->itemState & (ODS_SELECTED | ODS_FOCUS))) {
            const auto tint = !ink || ui::highContrast ? primaryColor() :
                              Annotations::palette[i] == 0xffffff ? inkColor() : Annotations::palette[i];
            Gdiplus::Pen ring(ui::color(tint), size * .07f);
            g.DrawEllipse(&ring, x - size * .39f, y - size * .39f, size * .78f, size * .78f);
        }
    }
    void controls() {
        for (HWND child : buttons) DestroyWindow(child);
        buttons.clear();
        styles.clear();
        pauseButton = undoButton = redoButton = inkButton = nullptr;
        toolCount = 0;
        if (words.active) {
            add(capture_keys::Close, L"返回截图", [this] { leaveText(); });
            textButton = add(capture_keys::Text, L"提取文字", [this] { showWords(); });
            words.copy = add(capture_keys::Copy, L"复制全部", [this] { copyWords(); }, true);
            EnableWindow(words.copy, FALSE);
            EnableWindow(textButton, FALSE);
            layout();
            SetFocus(window);
            return;
        }
        if (stage == Stage::Selecting) {
            ui::setSelected(add(capture_keys::Area, L"区域", [this] { choose(Mode::Area); }), mode == Mode::Area);
            ui::setSelected(add(capture_keys::Window, L"窗口", [this] { choose(Mode::Window); }), mode == Mode::Window);
            add(capture_keys::Full, L"全屏", [this] { choose(Mode::Full); });
            ui::setSelected(add(capture_keys::Text, L"提取文字", [this] { choose(Mode::Text); }), mode == Mode::Text);
        } else if (stage == Stage::Scrolling) {
            undoButton = add(capture_keys::Undo, L"撤回", [this] { undo(); });
            EnableWindow(undoButton, FALSE);
            pauseButton = add(capture_keys::Pause, manual ? L"追加" : L"暂停", [this] {
                if (manual) sample();
                else if (paused) resume();
                else pause(L"已暂停 · 调整页面后继续");
            });
            add(capture_keys::Finish, L"完成", [this] { finish(); }, true);
        } else {
            if (marks.active) annotationControls();
            if (!editingPin) ui::setSelected(add(stage == Stage::Review ? capture_keys::Edit : capture_keys::Count, L"标注", [this] {
                if (stage == Stage::Selected) {
                    image = selection();
                    shade.reset();
                    review(true);
                } else {
                    marks.active = !marks.active;
                    controls();
                }
            }), marks.active);
            if (stage == Stage::Review) toolHint();
            if (stage == Stage::Selected) add(capture_keys::Scroll, L"长截图", [this] { scroll(); });
            outputs();
        }
        add(capture_keys::Close, L"取消", [this] { DestroyWindow(window); });
        layout();
        SetFocus(window);
    }
    void layout() {
        if (buttons.empty()) return;
        RECT r{};
        GetClientRect(window, &r);
        const int gap = ui::px(window, 6), pad = ui::px(window, 10);
        const int desired = toolCount ? 786 : int(buttons.size()) * 76 + 20;
        const int barWidth = std::min(anchored() ? width(work) : width(r), ui::px(window, desired));
        const int barHeight = ui::px(window, toolCount ? 112 : 74);
        int x = (width(r) - barWidth) / 2, y = pad;
        if (anchored()) {
            RECT picture{};
            if (!IntersectRect(&picture, &anchoredImage, &monitor)) picture = anchoredImage;
            x = std::clamp<int>((picture.left + picture.right - barWidth) / 2, work.left, work.right - barWidth);
            y = picture.bottom + gap;
            if (y + barHeight > work.bottom) y = picture.top - gap - barHeight;
            if (y < work.top) y = work.bottom - barHeight;
            RECT controls{x, y, x + barWidth, y + barHeight}, host{};
            UnionRect(&host, &picture, &controls);
            OffsetRect(&picture, -host.left, -host.top);
            OffsetRect(&controls, -host.left, -host.top);
            canvasRect = picture;
            x = controls.left;
            y = controls.top;
            SetWindowPos(window, HWND_TOPMOST, host.left, host.top, width(host), height(host), SWP_NOACTIVATE);
            const int corners = ui::px(window, 26);
            HRGN shape = CreateRectRgnIndirect(&picture);
            HRGN dock = CreateRoundRectRgn(controls.left, controls.top, controls.right + 1, controls.bottom + 1,
                                           corners, corners);
            const bool ok = shape && dock && CombineRgn(shape, shape, dock, RGN_OR) != ERROR &&
                            SetWindowRgn(window, shape, TRUE);
            if (dock) DeleteObject(dock);
            if (!ok) {
                if (shape) DeleteObject(shape);
                throw std::runtime_error(u8"无法显示原位标注工具。");
            }
        } else if (stage == Stage::Selected) {
            const int left = width(selected) < barWidth || fullSelection() ?
                             (selected.left + selected.right - barWidth) / 2 : selected.right - barWidth;
            x = std::clamp(left, 0, width(r) - barWidth);
            y = selected.bottom + gap;
            if (y + barHeight > height(r)) y = selected.top - gap - barHeight;
            if (y < 0) y = height(r) - pad - barHeight;
        } else if (stage != Stage::Selecting) {
            y = height(r) - barHeight;
        }
        toolbar = {x, y, x + barWidth, y + barHeight};
        auto row = [&](size_t start, size_t end, int top) {
            const int step = (barWidth - pad * 2 + gap) / int(end - start);
            for (auto i = start; i < end; ++i) {
                MoveWindow(buttons[i], x + pad + int(i - start) * step, y + ui::px(window, top),
                           step - gap, ui::px(window, 32), TRUE);
                SendMessageW(buttons[i], WM_SETFONT, reinterpret_cast<WPARAM>(ui::font(window)), TRUE);
            }
        };
        if (toolCount) row(0, toolCount, 33);
        if (styles.empty()) row(toolCount, buttons.size(), 33);
        else {
            const int available = barWidth - pad * 2;
            const int step = std::min(ui::px(window, 26), available * 36 / 100 / int(styles.size()));
            for (int i = 0; i < int(styles.size()); ++i)
                MoveWindow(styles[i], x + pad + i * step, y + ui::px(window, 71), step, ui::px(window, 32), TRUE);
            const int left = x + pad + step * int(styles.size()) + gap;
            const auto start = toolCount + styles.size();
            const int stride = (x + barWidth - pad - left + gap) / int(buttons.size() - start);
            for (auto i = start; i < buttons.size(); ++i)
                MoveWindow(buttons[i], left + int(i - start) * stride, y + ui::px(window, 71),
                           std::max(1, stride - gap), ui::px(window, 32), TRUE);
        }
        InvalidateRect(window, nullptr, FALSE);
    }
    // Prefer a dock outside the selected pixels. On older Windows builds
    // without WDA_EXCLUDEFROMCAPTURE, take overlapping samples on demand
    // with the entire preview hidden, never append a black toolbar.
    RECT dock() const {
        int w = std::min(width(work), ui::px(window, 312));
        int h = std::min(height(work), ui::px(window, 360));
        auto r = centered(work, w, h);
        const int gap = ui::px(window, 12);
        if (work.right - source.right >= w + gap) OffsetRect(&r, source.right + gap - r.left, 0);
        else if (source.left - work.left >= w + gap) OffsetRect(&r, source.left - gap - r.right, 0);
        else if (work.bottom - source.bottom >= h + gap) OffsetRect(&r, 0, source.bottom + gap - r.top);
        else if (source.top - work.top >= h + gap) OffsetRect(&r, 0, source.top - gap - r.bottom);
        else OffsetRect(&r, work.right - r.right, 0);
        return r;
    }
    void scroll() {
        if (count(width(source), height(source)) > 16'000'000)
            throw std::runtime_error(u8"请将滚动区域缩小到 1600 万像素以内。");
        shade.reset();
        auto stitched = selection()->panorama();
        image = std::move(stitched);
        stage = Stage::Scrolling;
        RECT r = dock();
        SetWindowPos(window, HWND_TOPMOST, r.left, r.top, width(r), height(r), SWP_NOACTIVATE);
        RECT overlap{};
        if (IntersectRect(&overlap, &r, &source)) {
            constexpr DWORD exclude = 0x11;
            DWORD affinity = 0;
            OSVERSIONINFOEXW v{};
            v.dwOSVersionInfoSize = sizeof(v);
            v.dwBuildNumber = 19041;
            manual = !VerifyVersionInfoW(&v, VER_BUILDNUMBER,
                                          VerSetConditionMask(0, VER_BUILDNUMBER, VER_GREATER_EQUAL)) ||
                     !SetWindowDisplayAffinity(window, exclude) ||
                     !GetWindowDisplayAffinity(window, &affinity) || affinity != exclude;
        }
        controls();
        if (manual) message(L"向下滚动后点「追加」，保留重叠区域");
        else resume();
    }
    void pause(const wchar_t *text) {
        KillTimer(window, ScrollTimer);
        paused = true;
        SetWindowTextW(pauseButton, manual ? L"追加" : L"继续");
        message(text);
    }
    void resume() {
        if (!SetTimer(window, ScrollTimer, 300, nullptr)) {
            manual = true;
            pause(L"向下滚动后点「追加」");
            return;
        }
        paused = false;
        SetWindowTextW(pauseButton, L"暂停");
        message(L"缓慢向下滚动" + capture_keys::hint(*pins.keys, capture_keys::Pause) +
                capture_keys::hint(*pins.keys, capture_keys::Finish));
    }
    void sample() {
        if (stage != Stage::Scrolling || (paused && !manual)) return;
        Image next;
        try {
            if (manual) {
                ShowWindow(window, SW_HIDE);
                DwmFlush();
            }
            next = Frame::grab(source);
            if (manual) ShowWindow(window, SW_SHOWNOACTIVATE);
        } catch (...) {
            if (manual) ShowWindow(window, SW_SHOWNOACTIVATE);
            pause(L"取图失败，请检查屏幕状态后重试");
            return;
        }
        const int rows = image->push(*next);
        next.reset();
        if (rows > 0) {
            EnableWindow(undoButton, TRUE);
            message(L"已拼接至 " + std::to_wstring(image->h) + L" 像素 · " +
                    (manual ? L"滚动后点追加" : L"继续向下滚动"));
        } else if (rows == -1) {
            message(L"未能对齐，请回滚一小段再缓慢向下");
        } else if (rows == -2) {
            pause(L"已达拼接上限，可撤回或完成");
            EnableWindow(pauseButton, FALSE);
        }
    }
    void undo() {
        if (!image->undo()) return;
        EnableWindow(undoButton, FALSE);
        EnableWindow(pauseButton, TRUE);
        pause(manual ? L"已撤回 · 回滚页面后点追加" : L"已撤回 · 回滚页面后点继续");
    }
    void finish() {
        if (!manual && !paused) sample();
        KillTimer(window, ScrollTimer);
        SetWindowDisplayAffinity(window, WDA_NONE);
        review(false);
    }
    void review(bool annotate) {
        stage = Stage::Review;
        reviewScale = 1;
        reviewOffset = reviewX = 0;
        marks.active = annotate;
        if (!editingPin || !pins.images.at(editingPin).original)
            marks.unit = std::min(GetDpiForWindow(window) / 96.f, std::max(.5f, std::min(image->w, image->h) / 32.f));
        if (annotate && !IsRectEmpty(&source)) {
            anchoredImage = source;
            Pins::disableSystemFrame(window);
            controls();
            return;
        }
        int w = std::clamp(image->w + ui::px(window, 20), ui::px(window, 580), ui::px(window, 1080));
        int h = std::clamp(image->h + ui::px(window, 132), ui::px(window, 320), ui::px(window, 850));
        RECT r = centered(work, std::min(width(work), w), std::min(height(work), h));
        SetWindowPos(window, HWND_TOPMOST, r.left, r.top, width(r), height(r), SWP_NOACTIVATE);
        controls();
    }
    RECT viewport() const {
        if (anchored()) return canvasRect;
        RECT client{};
        GetClientRect(window, &client);
        const int pad = ui::px(window, 10);
        return {pad, pad, client.right - pad, toolbar.top - pad};
    }
    RECT reviewTarget() {
        RECT preview = viewport();
        if (anchored()) {
            RECT host{};
            GetWindowRect(window, &host);
            auto base = anchoredImage;
            OffsetRect(&base, -host.left, -host.top);
            auto target = centered(base, std::max(1, int(width(base) * reviewScale)),
                                    std::max(1, int(height(base) * reviewScale)));
            OffsetRect(&target, reviewX, reviewOffset);
            return target;
        }
        auto target = fit(preview, image->w, image->h);
        if (stage != Stage::Review) return target;
        target = centered(preview, std::max(1, int(width(target) * reviewScale)),
                          std::max(1, int(height(target) * reviewScale)));
        const int maxY = std::max(0, (height(target) - height(preview) + 1) / 2);
        const int maxX = std::max(0, (width(target) - width(preview) + 1) / 2);
        reviewOffset = std::clamp(reviewOffset, -maxY, maxY);
        reviewX = std::clamp(reviewX, -maxX, maxX);
        OffsetRect(&target, reviewX, reviewOffset);
        return target;
    }
    void beginMark(POINT pt) {
        if (editor) { endText(); return; }
        auto target = reviewTarget(), visible = viewport();
        if (!PtInRect(&target, pt) || !PtInRect(&visible, pt)) return;
        marks.begin(Annotations::pixel(pt, target, *image));
        if (marks.tool == Annotations::Write) {
            int w = std::min(width(visible), ui::px(window, 260)), h = ui::px(window, 28);
            editor = ui::control(window, L"EDIT", L"", ES_AUTOHSCROLL | WS_BORDER);
            MoveWindow(editor, std::min(pt.x, visible.right - w), std::min(pt.y, visible.bottom - h), w, h, TRUE);
            SendMessageW(editor, WM_SETFONT, reinterpret_cast<WPARAM>(ui::font(window, 16)), TRUE);
            SendMessageW(editor, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"输入文字，回车确认"));
            if (editingText) editingText(true);
            SetFocus(editor);
        } else if (marks.pending) SetCapture(window);
        refreshHistory();
        InvalidateRect(window, nullptr, FALSE);
    }
    RECT sizeTag(RECT r) const {
        const int pad = ui::px(window, 10);
        RECT tag = ui::rect(window, 0, 0, 134, 26);
        OffsetRect(&tag, std::min(r.left, local().right - tag.right),
                   r.top > tag.bottom + pad ? r.top - tag.bottom - pad : r.top);
        return tag;
    }
    void updateSelection(RECT next) {
        if (EqualRect(&selected, &next)) return;
        // Only the swept edges, outline and moving size label change. The
        // shared interior stays untouched, even for a nearly full-screen drag.
        RECT outer{}, common{};
        UnionRect(&outer, &selected, &next);
        const int pad = ui::px(window, 6);
        InflateRect(&outer, pad, pad);
        if (IntersectRect(&common, &selected, &next) && InflateRect(&common, -pad, -pad) && !IsRectEmpty(&common)) {
            const RECT edges[] = {{outer.left, outer.top, outer.right, common.top},
                                  {outer.left, common.bottom, outer.right, outer.bottom},
                                  {outer.left, common.top, common.left, common.bottom},
                                  {common.right, common.top, outer.right, common.bottom}};
            for (const RECT &edge : edges) InvalidateRect(window, &edge, FALSE);
        } else InvalidateRect(window, &outer, FALSE);
        if (dragging) {
            RECT oldTag = sizeTag(selected), newTag = sizeTag(next);
            InvalidateRect(window, &oldTag, FALSE);
            InvalidateRect(window, &newTag, FALSE);
        }
        selected = next;
    }
    void paintSelection(HDC dc, RECT bounds) {
        if (fullSelection()) {
            image->draw(dc, bounds);
            return;
        }
        // The desktop is frozen for this selection. Keep one dimmed copy
        // instead of allocating and alpha-blending a screen on each move.
        if (!shade) {
            try { shade = Frame::allocate(image->w, image->h); }
            catch (const std::runtime_error &) {
                image->draw(dc, bounds);
                Gdiplus::Graphics g(dc);
                if (!IsRectEmpty(&selected))
                    g.ExcludeClip(Gdiplus::Rect(selected.left, selected.top, width(selected), height(selected)));
                Gdiplus::SolidBrush dim(Gdiplus::Color(105, 0, 0, 0));
                g.FillRectangle(&dim, 0, 0, width(bounds), height(bounds));
                return;
            }
            const BYTE *src = image->pixels();
            BYTE *dst = shade->bits;
            const auto bytes = image->size();
            for (size_t i = 0; i < bytes; i += 4) {
                dst[i] = BYTE(src[i] * 150 / 255);
                dst[i + 1] = BYTE(src[i + 1] * 150 / 255);
                dst[i + 2] = BYTE(src[i + 2] * 150 / 255);
                dst[i + 3] = 255;
            }
        }
        if (IsRectEmpty(&selected)) {
            shade->draw(dc, bounds);
            return;
        }
        // BeginPaint's clip includes the non-rectangular update region.
        int saved = SaveDC(dc);
        if (ExcludeClipRect(dc, selected.left, selected.top, selected.right, selected.bottom) != NULLREGION)
            shade->draw(dc, bounds);
        RestoreDC(dc, saved);
        saved = SaveDC(dc);
        if (IntersectClipRect(dc, selected.left, selected.top, selected.right, selected.bottom) != NULLREGION)
            image->draw(dc, bounds);
        RestoreDC(dc, saved);
    }
    void paint() {
        ui::Paint p(window, stage == Stage::Scrolling || stage == Stage::Review);
        const auto &colors = ui::palette();
        const int pad = ui::px(window, 10);
        if (stage == Stage::Scrolling || stage == Stage::Review) {
            ui::background(p.dc, p.bounds, surface());
            const RECT preview = viewport();
            const RECT target = reviewTarget();
            const int saved = SaveDC(p.dc);
            IntersectClipRect(p.dc, preview.left, preview.top, preview.right, preview.bottom);
            image->draw(p.dc, target);
            marks.preview(p.dc, target, *image);
            if (anchored() && (!editingPin || !pins.images.at(editingPin).borderless)) {
                auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
                SetDCBrushColor(p.dc, RGB(51, 204, 255));
                FrameRect(p.dc, &target, brush);
            }
            RestoreDC(p.dc, saved);
        } else {
            paintSelection(p.dc, p.bounds);
            if (!IsRectEmpty(&selected)) {
                Gdiplus::Graphics g(p.dc);
                Gdiplus::Rect area(selected.left, selected.top, width(selected), height(selected));
                Gdiplus::Pen outline(ui::color(colors.accent), float(ui::px(window, 2)));
                g.DrawRectangle(&outline, area);
                if (stage == Stage::Selected && !dragging && !fullSelection() && !words.active) {
                    const int radius = ui::px(window, 4);
                    Gdiplus::SolidBrush fill(Gdiplus::Color::White);
                    handles([&](int, int x, int y) {
                        g.FillEllipse(&fill, x - radius, y - radius, radius * 2, radius * 2);
                        g.DrawEllipse(&outline, x - radius, y - radius, radius * 2, radius * 2);
                    });
                }
            }
        }
        if (words.active) words.highlight(p.dc, textArea(), textClip());
        if (dragging) {
            RECT tag = sizeTag(selected);
            ui::background(p.dc, tag, surface());
            ui::label(p.dc, window, std::to_wstring(width(selected)) + L" × " + std::to_wstring(height(selected)),
                      tag, 12, inkColor(), DT_SINGLELINE | DT_CENTER | DT_VCENTER);
            return;
        }
        {
            Gdiplus::Graphics g(p.dc);
            g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
            const uint32_t line = ui::highContrast ? inkColor() : 0xd6dee8;
            ui::round(g, {toolbar.left + .5f, toolbar.top + .5f, width(toolbar) - 1.f, height(toolbar) - 1.f},
                      float(ui::px(window, 13)), surface(), line, 1.f);
            Gdiplus::Pen divider(ui::color(line));
            if (toolCount) {
                const int y = toolbar.top + ui::px(window, 68);
                g.DrawLine(&divider, int(toolbar.left + pad), y, int(toolbar.right - pad), y);
            } else if (stage == Stage::Selected || stage == Stage::Review) {
                const int step = (width(toolbar) - pad * 2 + ui::px(window, 6)) / int(buttons.size());
                for (size_t i = 1; i < buttons.size(); ++i) {
                    if (buttons[i] != pinButton && i + 1 != buttons.size()) continue;
                    const int x = toolbar.left + pad + int(i) * step - ui::px(window, 3);
                    g.DrawLine(&divider, x, int(toolbar.top + ui::px(window, 40)),
                               x, int(toolbar.top + ui::px(window, 58)));
                }
            }
        }
        RECT label{toolbar.left + pad, toolbar.top, toolbar.right - pad, toolbar.top + ui::px(window, 33)};
        ui::label(p.dc, window, status, label, 12, ui::highContrast ? inkColor() : 0x546378, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_END_ELLIPSIS);
    }
    bool keyboard(HWND root, UINT key, UINT mods, bool repeated = false) {
        using namespace capture_keys;
        const bool pinned = pins.images.count(root) != 0;
        if (!pinned && (modal || !window || root != window)) return false;
        const auto context = pinned ? Pinned : stage == Stage::Selecting ? Selecting :
                             stage == Stage::Selected ? Selected : stage == Stage::Scrolling ? Scrolling : Review;
        const int action = pins.keys->action(context, key, mods);
        if (!pinned && words.active) {
            if (repeated && action != ZoomIn && action != ZoomOut) return true;
            if (key == 'A' && mods == MOD_CONTROL) {
                words.select(textArea(), {}, 2);
                InvalidateRect(window, nullptr, FALSE);
                return true;
            }
            if (action == Close) { leaveText(); return true; }
            if (action == Copy) { copyWords(); return true; }
            if (action == Text) { showWords(); return true; }
            if (action != ZoomIn && action != ZoomOut && action != Fit) return true;
        }
        if (action == Count) {
            if (!pinned || (mods && mods != MOD_SHIFT) || key < VK_LEFT || key > VK_DOWN) return false;
            RECT r{};
            GetWindowRect(root, &r);
            const int step = mods ? 10 : 1;
            OffsetRect(&r, key == VK_LEFT ? -step : key == VK_RIGHT ? step : 0,
                       key == VK_UP ? -step : key == VK_DOWN ? step : 0);
            if (MonitorFromRect(&r, MONITOR_DEFAULTTONULL))
                SetWindowPos(root, nullptr, r.left, r.top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            return true;
        }
        if (repeated && action != ZoomIn && action != ZoomOut) return true;
        if (pinned) {
            pins.perform(root, action);
            return true;
        }
        if ((dragging || marks.pending) && action != Close) return true;
        if (stage == Stage::Selecting && (action == Text || action == Pin || action == Scroll)) {
            choose(action == Text ? Mode::Text : action == Pin ? Mode::Pin : Mode::Long);
            return true;
        }
        switch (action) {
        case Area: choose(Mode::Area); break;
        case Window: choose(Mode::Window); break;
        case Toggle: choose(mode == Mode::Window ? Mode::Area : Mode::Window); break;
        case Full: choose(Mode::Full); break;
        case Scroll: scroll(); break;
        case Pin: ui::command(reinterpret_cast<LPARAM>(pinButton)); break;
        case Text: ui::command(reinterpret_cast<LPARAM>(textButton)); break;
        case Save: ui::command(reinterpret_cast<LPARAM>(saveButton)); break;
        case Copy: copy(); break;
        case Close: DestroyWindow(window); break;
        case Pause:
            if (IsWindowEnabled(pauseButton)) ui::command(reinterpret_cast<LPARAM>(pauseButton));
            break;
        case Undo:
            if (stage == Stage::Review) undoMark();
            else if (IsWindowEnabled(undoButton)) undo();
            break;
        case Edit:
            if (editingPin) pinSelection();
            else { marks.active = !marks.active; controls(); }
            break;
        case Redo: undoMark(true); break;
        case Pencil: selectTool(Annotations::Pencil); break;
        case Marker: selectTool(Annotations::Marker); break;
        case Mosaic: selectTool(Annotations::Mosaic); break;
        case Finish: finish(); break;
        case ZoomIn: case ZoomOut: case Fit:
            reviewScale = action == Fit ? 1. : std::clamp(reviewScale * (action == ZoomIn ? 1.25 : .8), .25, 16.);
            if (action == Fit) reviewOffset = reviewX = 0;
            message(L"截图预览 · " + std::to_wstring(int(reviewScale * 100)) + L"% · 滚轮上下浏览，Shift + 滚轮左右浏览");
            break;
        }
        return true;
    }
    LRESULT handle(UINT m, WPARAM a, LPARAM b) {
        POINT pt{GET_X_LPARAM(b), GET_Y_LPARAM(b)};
        const bool selecting = stage == Stage::Selecting || stage == Stage::Selected;
        if (words.active) {
            switch (m) {
            case WM_SETCURSOR:
                if (reinterpret_cast<HWND>(a) == window && LOWORD(b) == HTCLIENT) {
                    GetCursorPos(&pt);
                    ScreenToClient(window, &pt);
                    const auto clip = textClip();
                    SetCursor(LoadCursorW(nullptr, words.page && PtInRect(&clip, pt) ? IDC_IBEAM : IDC_ARROW));
                    return TRUE;
                }
                break;
            case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: {
                auto area = textArea(), clip = textClip();
                if (PtInRect(&clip, pt) && PtInRect(&area, pt)) {
                    words.select(area, pt, m == WM_LBUTTONDBLCLK ? 1 : 0, true);
                    if (words.dragging) SetCapture(window);
                    if (words.page) message(words.selected ? L"已选中文字" : L"拖选文字后复制");
                }
                return 0;
            }
            case WM_MOUSEMOVE:
                if (words.dragging) {
                    words.select(textArea(), pt, 0);
                    const auto clip = textClip();
                    InvalidateRect(window, &clip, FALSE);
                }
                return 0;
            case WM_LBUTTONUP:
                if (words.dragging) ReleaseCapture();
                return 0;
            case WM_CAPTURECHANGED: words.dragging = false; return 0;
            case WM_RBUTTONUP: leaveText(); return 0;
            }
        }
        switch (m) {
        case WM_ERASEBKGND: return 1;
        case WM_PAINT: paint(); return 0;
        case WM_DRAWITEM:
            drawControl(reinterpret_cast<DRAWITEMSTRUCT *>(b));
            return TRUE;
        case WM_COMMAND:
            if (editor && reinterpret_cast<HWND>(b) == editor) {
                if (HIWORD(a) == EN_KILLFOCUS) endText();
                return 0;
            }
            if (!modal) ui::command(b);
            return 0;
        case WM_SETCURSOR:
            if (marks.active && reinterpret_cast<HWND>(a) == window) {
                GetCursorPos(&pt);
                ScreenToClient(window, &pt);
                auto target = reviewTarget(), visible = viewport();
                if (PtInRect(&target, pt) && PtInRect(&visible, pt)) {
                    SetCursor(LoadCursorW(nullptr, marks.tool == Annotations::Write ? IDC_IBEAM : IDC_CROSS));
                    return TRUE;
                }
            }
            if (selecting && reinterpret_cast<HWND>(a) == window) {
                GetCursorPos(&pt);
                ScreenToClient(window, &pt);
                auto cursor = IDC_CROSS;
                switch (dragging ? grip : hit(pt)) {
                case HTCAPTION: cursor = IDC_SIZEALL; break;
                case HTTOP: case HTBOTTOM: cursor = IDC_SIZENS; break;
                case HTLEFT: case HTRIGHT: cursor = IDC_SIZEWE; break;
                case HTTOPLEFT: case HTBOTTOMRIGHT: cursor = IDC_SIZENWSE; break;
                case HTBOTTOMLEFT: case HTTOPRIGHT: cursor = IDC_SIZENESW; break;
                }
                SetCursor(LoadCursorW(nullptr, cursor));
                return TRUE;
            }
            break;
        case WM_MOUSEWHEEL:
            if (stage == Stage::Review && (!marks.pending || editor)) {
                endText();
                const int delta = GET_WHEEL_DELTA_WPARAM(a);
                if (anchored()) {
                    reviewScale = std::clamp(reviewScale * std::pow(1.15, double(delta) / WHEEL_DELTA), .25, 16.);
                } else {
                    auto &offset = GET_KEYSTATE_WPARAM(a) & MK_SHIFT ? reviewX : reviewOffset;
                    offset += delta * ui::px(window, 64) / WHEEL_DELTA;
                }
                InvalidateRect(window, nullptr, FALSE);
            }
            return 0;
        case WM_RBUTTONUP:
            if (modal) return 0;
            if (editor) endText();
            else if (marks.pending) {
                marks.pending.reset();
                ReleaseCapture();
                InvalidateRect(window, nullptr, FALSE);
            } else if (editingPin) pinSelection();
            else if (marks.active) { marks.active = false; controls(); }
            else DestroyWindow(window);
            return 0;
        case WM_LBUTTONDBLCLK:
            if (stage == Stage::Selected && PtInRect(&selected, pt)) copy();
            return 0;
        case WM_LBUTTONDOWN:
            if (marks.active && !modal) { beginMark(pt); return 0; }
            if (!selecting || modal) break;
            if (stage == Stage::Selecting && mode == Mode::Window) {
                selected = windowAt(pt);
                accept();
            } else {
                if (stage == Stage::Selected) mode = Mode::Area;
                anchor = pt;
                initial = stage == Stage::Selected ? selected : RECT{};
                grip = hit(pt);
                selected = initial;
                dragging = true;
                SetCapture(window);
                for (auto button : buttons) ShowWindow(button, SW_HIDE);
                InvalidateRect(window, nullptr, FALSE);
            }
            return 0;
        case WM_MOUSEMOVE:
            if (marks.pending && !editor) {
                marks.extend(Annotations::pixel(pt, reviewTarget(), *image));
                InvalidateRect(window, nullptr, FALSE);
            } else if (dragging) updateSelection(dragged(pt));
            else if (stage == Stage::Selecting) updateSelection(windowAt(pt));
            return 0;
        case WM_LBUTTONUP:
            if (marks.pending && !editor) {
                marks.extend(Annotations::pixel(pt, reviewTarget(), *image));
                marks.commit();
                ReleaseCapture();
                refreshHistory();
                InvalidateRect(window, nullptr, FALSE);
            } else if (dragging) {
                dragging = false;
                ReleaseCapture();
                const bool click = std::abs(pt.x - anchor.x) < 2 && std::abs(pt.y - anchor.y) < 2;
                selected = click ? (IsRectEmpty(&initial) ? windowAt(pt) : initial) : dragged(pt);
                if (width(selected) < 2 || height(selected) < 2) choose(mode);
                else accept();
            }
            return 0;
        case WM_CAPTURECHANGED:
            if (marks.pending && !editor) {
                marks.pending.reset();
                InvalidateRect(window, nullptr, FALSE);
            }
            if (dragging) {
                dragging = false;
                choose(mode);
            }
            return 0;
        case WM_TIMER:
            if (a == ScrollTimer && stage == Stage::Scrolling && !paused && !manual) sample();
            return 0;
        case WM_DISPLAYCHANGE:
            if (!modal && stage == Stage::Scrolling) {
                pause(L"屏幕已变化，请完成并重新截图");
                EnableWindow(pauseButton, FALSE);
            } else if (!modal && selecting) DestroyWindow(window);
            return 0;
        case WM_DESTROY:
            dragging = false;
            KillTimer(window, ScrollTimer);
            return 0;
        case WM_CLOSE:
            if (modal) return 0;
            break;
        }
        return DefWindowProcW(window, m, a, b);
    }
    static LRESULT CALLBACK proc(HWND w, UINT m, WPARAM a, LPARAM b) {
        if (m == WM_NCCREATE)
            SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW *>(b)->lpCreateParams));
        auto *self = reinterpret_cast<Studio *>(GetWindowLongPtrW(w, GWLP_USERDATA));
        if (!self || !self->window) return DefWindowProcW(w, m, a, b);
        if (m == WM_NCDESTROY) {
            self->cleanup();
            return DefWindowProcW(w, m, a, b);
        }
        try {
            return self->handle(m, a, b);
        } catch (const std::exception &e) {
            if (self->stage == Stage::Scrolling) self->pause(L"拼接已暂停，可完成并保存现有内容");
            MessageBoxW(w, ui::wide(e.what()).c_str(), L"截图", MB_OK | MB_ICONWARNING);
            return 0;
        }
    }
};
} // namespace screen
