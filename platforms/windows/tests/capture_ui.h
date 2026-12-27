// Invoked by the existing interactive --ui-test in an in-memory profile.
// Never write the user's clipboard or save pixels from their desktop.
void testCaptureUI(App &state, const std::filesystem::path &output) {
    auto check = [](bool ok, const char *message) {
        if (!ok) throw std::runtime_error(message);
    };
    auto &studio = state.shots;
    auto &ocr = studio.ocr;
    check(!studio.active() && !ocr.window && !ocr.worker.valid() && studio.pins.images.empty(),
          "Capture allocated windows or an OCR job on startup");
    check(!state.settings.shortcutFor(App::ScreenshotKey).enabled && state.settings.shortcutFor(App::ScreenshotKey).key == 'S' &&
          state.settings.shortcutFor(App::ScreenshotKey).modifiers == (MOD_CONTROL | MOD_ALT) &&
          !state.settings.shortcutFor(App::TextKey).enabled && state.settings.shortcutFor(App::TextKey).key == 'T' &&
          state.settings.shortcutFor(App::TextKey).modifiers == (MOD_CONTROL | MOD_ALT), "Unexpected capture shortcuts");
    state.settings.clipboard = false;
    state.optionsChanged();
    state.settings.width = 320;
    state.settingsCategory = 3;
    state.show(false, false);
    state.openSettings();
    auto &shot = state.shortcuts[App::ScreenshotKey];
    auto &text = state.shortcuts[App::TextKey];
    check(IsWindowEnabled(shot.recorder) && IsWindowEnabled(text.recorder), "Shortcuts depend on clipboard");
    ui::command(reinterpret_cast<LPARAM>(shot.recorder));
    state.stopRecording(VK_F8, 0);
    check(shot.pending.key == VK_F8 && shot.pending.modifiers == 0, "Single global key not recorded");
    ui::command(reinterpret_cast<LPARAM>(shot.recorder));
    state.stopRecording('B', MOD_CONTROL | MOD_SHIFT);
    check(shot.pending.key == 'B' && text.pending.key == 'T' && state.settings.shortcutFor(App::ScreenshotKey).key == 'S',
          "Unapplied shortcut changed other bindings");
    HWND globalPicker = nullptr, localPicker = nullptr;
    for (const auto &position : state.settingsPositions) {
        wchar_t name[32]{};
        GetClassNameW(position.control, name, 32);
        if (lstrcmpiW(name, L"COMBOBOX") != 0) continue;
        if (!globalPicker) globalPicker = position.control;
        else localPicker = position.control;
    }
    check(globalPicker && localPicker, "Missing screenshot action selectors");
    check(SendMessageW(globalPicker, CB_GETCOUNT, 0, 0) == 8 &&
          SendMessageW(localPicker, CB_GETCOUNT, 0, 0) == capture_keys::Count - capture_keys::Area,
          "Missing configurable commands");
    RECT bounds{};
    GetClientRect(state.settingsView, &bounds);
    for (const auto &position : state.settingsPositions) {
        RECT r{};
        GetWindowRect(position.control, &r);
        MapWindowPoints(nullptr, state.settingsView, reinterpret_cast<POINT *>(&r), 2);
        check(r.left >= 0 && r.right <= bounds.right + 1, "Capture settings overflowed a 320-DIP panel");
    }
    auto localButton = [&](const wchar_t *title) {
        HWND result = nullptr;
        for (HWND child : state.settingsControls)
            if (ui::text(child) == title) result = child;
        check(result != nullptr, "Missing local binding action");
        ui::command(reinterpret_cast<LPARAM>(result));
    };
    auto &keys = state.settings.bindings;
    auto recordLocal = [&](UINT key, UINT mods) {
        ui::command(reinterpret_cast<LPARAM>(state.shortcuts[capture_keys::Area].recorder));
        state.stopRecording(key, mods);
        localButton(L"应用");
    };
    recordLocal('B', 0);
    check(keys.action(capture_keys::Selecting, 'B', 0) == capture_keys::Area &&
          keys.action(capture_keys::Selecting, 'A', 0) == capture_keys::Count, "Local remap kept its old key");
    recordLocal('W', 0);
    check(keys.action(capture_keys::Selecting, 'B', 0) == capture_keys::Area, "Conflict discarded the old local key");
    localButton(L"启用此快捷键");
    check(keys.action(capture_keys::Selecting, 'B', 0) == capture_keys::Count, "Local switch did not disable binding");
    localButton(L"恢复默认");
    check(keys.action(capture_keys::Selecting, 'A', 0) == capture_keys::Area, "Reset did not restore default key");
    SendMessageW(globalPicker, CB_SETCURSEL, 1, 0);
    state.changes.at(globalPicker)();
    ui::command(reinterpret_cast<LPARAM>(text.recorder));
    state.stopRecording('Q', 0);
    check(text.pending.key == 'Q' && !text.pending.modifiers, "Single global letter was not recorded");
    // Reserve unused high function keys briefly, avoiding normal user shortcuts.
    constexpr UINT mods = MOD_CONTROL | MOD_ALT | MOD_SHIFT;
    for (UINT key = VK_F13; key <= VK_F24 && !text.id; ++key)
        state.registerShortcut(shot.id ? App::TextKey : App::ScreenshotKey, {key, mods, true});
    check(shot.id && text.id && shot.id != text.id, "Cannot register independent screenshot shortcuts");
    const UINT registered = text.id;
    check(!state.registerShortcut(App::TextKey, {shot.key, mods, true}) && text.id == registered,
          "Conflict replaced a live hotkey");
    state.registerShortcut(App::TextKey, state.settings.shortcutFor(App::TextKey));
    state.registerShortcut(App::ScreenshotKey, state.settings.shortcutFor(App::ScreenshotKey));
    check(!shot.id && !text.id, "Disabled capture shortcuts remained registered");
    state.inSettings = false;
    state.layout();

    // Real GDI screen capture only for monitor/overlay routing. Replace the
    // image before testing persistence or long scrolling.
    studio.begin(screen::Mode::Full);
    check(studio.stage == screen::Studio::Stage::Selected && studio.image->w == screen::width(studio.monitor) &&
          studio.image->h == screen::height(studio.monitor) && studio.image->pixels()[3] == 255 &&
          IsWindowVisible(state.window), "Full-screen capture hid the main panel or changed the monitor");
    RECT panelBounds{};
    if (FAILED(DwmGetWindowAttribute(state.window, DWMWA_EXTENDED_FRAME_BOUNDS, &panelBounds, sizeof(panelBounds))))
        GetWindowRect(state.window, &panelBounds);
    check(std::any_of(studio.windows.begin(), studio.windows.end(), [&](const RECT &r) {
        return EqualRect(&r, &panelBounds);
    }), "The main panel was missing from window capture");
    keys.values[capture_keys::Close].enabled = false;
    check(!studio.keyboard(studio.window, VK_ESCAPE, 0) && studio.window, "Disabled Esc closed overlay");
    keys.values[capture_keys::Close] = capture_keys::definitions[capture_keys::Close].preset;
    check(studio.keyboard(studio.window, 'W', 0), "Window shortcut failed");
    RECT target{studio.monitor.left + 20, studio.monitor.top + 40, studio.monitor.left + 84, studio.monitor.top + 160};
    studio.windows = {target, studio.monitor};
    SendMessageW(studio.window, WM_LBUTTONDOWN, 0, MAKELPARAM(42, 72));
    check(EqualRect(&studio.source, &target), "Wrong window bounds or hit-test order");
    studio.choose(screen::Mode::Area);
    SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(84, 160));
    SendMessageW(studio.window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(22, 42));
    UpdateWindow(studio.window);
    std::weak_ptr<screen::Frame> shade = studio.shade;
    SendMessageW(studio.window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(20, 40));
    UpdateWindow(studio.window);
    check(!shade.expired() && shade.lock() == studio.shade, "Dragging rebuilt the desktop shade");
    SendMessageW(studio.window, WM_LBUTTONUP, 0, MAKELPARAM(20, 40));
    check(EqualRect(&studio.source, &target), "Reverse-drag selection changed physical coordinates");
    const auto toolbarButtons = studio.buttons;
    auto primaryAction = [&]() {
        std::wstring label;
        for (auto control : studio.buttons) {
            if (!ui::buttons.at(control).primary) continue;
            check(label.empty(), "Capture bar has competing primary actions");
            label = ui::text(control);
        }
        return label;
    };
    check(primaryAction() == L"复制", "Selection should emphasize copy");
    SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(52, 100));
    SendMessageW(studio.window, WM_LBUTTONUP, 0, MAKELPARAM(62, 104));
    OffsetRect(&target, 10, 4);
    check(EqualRect(&studio.source, &target), "Moving selection resized or shifted it");
    SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(94, 164));
    SendMessageW(studio.window, WM_LBUTTONUP, 0, MAKELPARAM(110, 177));
    check(screen::width(studio.source) == 80 && screen::height(studio.source) == 133,
          "Bottom-right grip failed to resize the selected image");
    check(studio.buttons == toolbarButtons && IsWindowVisible(studio.pinButton), "Adjusting selection rebuilt the toolbar");
    const auto initialBounds = studio.selected;
    const auto captureWindow = studio.window;
    const auto normalTextCopy = ocr.copyText;
    std::wstring inlineCopy;
    ocr.copyText = [&](HWND, const std::wstring &value) { inlineCopy = value; return true; };
    check(std::any_of(studio.buttons.begin(), studio.buttons.end(), [](HWND button) {
        return ui::text(button) == L"原图选字";
    }), "Missing inline OCR action");
    studio.words.active = true;
    studio.words.w = screen::width(initialBounds);
    studio.words.h = screen::height(initialBounds);
    studio.controls();
    studio.words.load({L"项目周会", {{L"项目周会", {0, 10, 80, 20}}}});
    EnableWindow(studio.words.copy, TRUE);
    auto wordPoint = [&](int x) { return MAKELPARAM(initialBounds.left + x, initialBounds.top + 20); };
    SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, wordPoint(70));
    SendMessageW(studio.window, WM_MOUSEMOVE, MK_LBUTTON, wordPoint(50));
    SendMessageW(studio.window, WM_LBUTTONUP, 0, wordPoint(50));
    check(studio.keyboard(studio.window, 'C', MOD_CONTROL) && inlineCopy == L"周会" &&
          studio.window == captureWindow && !ocr.window && EqualRect(&initialBounds, &studio.selected),
          "Inline word copy moved the original screenshot or opened an editor");
    studio.keyboard(studio.window, 'A', MOD_CONTROL);
    ui::command(reinterpret_cast<LPARAM>(studio.words.copy));
    check(inlineCopy == L"项目周会", "Inline select-all failed");
    studio.keyboard(studio.window, VK_ESCAPE, 0);
    check(!studio.words.active && !studio.words.page && studio.window == captureWindow &&
          IsWindowVisible(studio.pinButton), "Back did not release inline OCR or restore screenshot");
    ocr.copyText = normalTextCopy;
    studio.source = target;
    auto page = screen::Frame::allocate(64, 156);
    for (int y = 0; y < page->h; ++y)
        for (int x = 0; x < page->w; ++x) {
            auto *p = page->bits + (y * page->w + x) * 4;
            p[0] = p[1] = p[2] = static_cast<BYTE>((x * 31 + y * 53 + y * x) % 251);
            p[3] = 255;
        }
    // Paint a stationary menu on each viewport and once on the full page.
    // The footer stays at the bottom while the document grows by 36 rows.
    auto withMenu = [&](int start, int rows) {
        auto tile = page->crop({0, start, 64, start + rows});
        for (int y = 0; y < rows; ++y) {
            auto *line = tile->bits + size_t(y) * tile->w * 4;
            for (int x = 0; x < 11; ++x) {
                BYTE value = (y >= rows - 8 || (y < 78 && y % 16 < 8)) ? 68 : 245;
                line[x * 4] = line[x * 4 + 1] = line[x * 4 + 2] = value;
            }
        }
        return tile;
    };
    auto initialMenu = withMenu(0, 120), expectedMenu = withMenu(0, 156);
    auto panorama = initialMenu->panorama();
    check(panorama->push(*withMenu(36, 120)) == 36 && panorama->h == 156 &&
          !memcmp(panorama->pixels(), expectedMenu->pixels(), expectedMenu->size()),
          "Stationary menu duplicated or document rows changed");
    check(panorama->undo() && panorama->h == 120 &&
          !memcmp(panorama->pixels(), initialMenu->pixels(), initialMenu->size()), "Menu undo changed pixels");
    studio.image = page->crop({0, 0, 64, 120});
    studio.selected = {0, 0, 64, 120};
    studio.scroll();
    check(shade.expired() && !studio.shade, "Scroll retained a desktop shade");
    studio.pause(L"自动化检查");
    auto next = page->crop({0, 36, 64, 156});
    check(studio.image->push(*next) == 36 && studio.image->push(*next) == 0 && studio.image->h == 156 &&
          !memcmp(studio.image->pixels(), page->pixels(), page->size()), "Stitch overlap corrupted BGRA rows");
    studio.undo();
    check(studio.paused && studio.image->h == 120 && !studio.image->undo(), "Undo silently re-appended a frame");
    check(studio.image->push(*next) == 36, "Cannot re-append after undo");
    studio.finish();
    check(studio.stage == screen::Studio::Stage::Review, "Finish did not show review");
    const auto path = output / L"synthetic-long.png";
    check(studio.image->save(path.wstring()), "Saving synthetic long screenshot failed");
    Gdiplus::Bitmap saved(path.c_str());
    auto decoded = screen::Frame::decode(saved);
    check(decoded->size() == page->size() && !memcmp(decoded->pixels(), page->pixels(), page->size()),
          "File decoder lost image rows or orientation");
    std::weak_ptr<screen::Frame> borrowed = studio.image;
    ui::command(reinterpret_cast<LPARAM>(studio.pinButton));
    check(!studio.active() && !studio.image && studio.pins.images.size() == 1 && !borrowed.expired() &&
          IsWindowVisible(state.window), "Pin did not transfer ownership or restore the panel");
    HWND pin = studio.pins.images.begin()->first;
    RECT before{}, after{};
    GetWindowRect(pin, &before);
    RECT client{};
    GetClientRect(pin, &client);
    MapWindowPoints(pin, nullptr, reinterpret_cast<POINT *>(&client), 2);
    check(before.left == target.left && before.top == target.top && screen::width(before) == page->w &&
          screen::height(before) == page->h && EqualRect(&before, &client), "Pin changed size, position or client bounds");
    check(!(GetClassLongPtrW(pin, GCL_STYLE) & CS_DROPSHADOW) &&
          !(GetWindowLongPtrW(pin, GWL_STYLE) & (WS_CAPTION | WS_THICKFRAME | WS_BORDER)) &&
          !GetWindow(pin, GW_CHILD), "Pin has permanent decorations or controls");
    auto alpha = [](HWND w) {
        BYTE value = 0;
        DWORD flags = 0;
        return GetLayeredWindowAttributes(w, nullptr, &value, &flags) && (flags & LWA_ALPHA) ? int(value) : -1;
    };
    using Pin = screen::Pins;
    check(alpha(pin) == 255, "Pin did not start opaque");
    HMENU actions = studio.pins.actionsMenu(pin);
    check(!(GetMenuState(actions, Pin::ToggleBorder, MF_BYCOMMAND) & MF_CHECKED) &&
          !studio.pins.images.at(pin).borderless, "New pin must have a visible border");
    studio.pins.perform(pin, Pin::ToggleBorder);
    GetWindowRect(pin, &after);
    check(studio.pins.images.at(pin).borderless && EqualRect(&before, &after), "Hiding border moved pin");
    HMENU levels = nullptr;
    for (int i = 0; i < GetMenuItemCount(actions) && !levels; ++i) levels = GetSubMenu(actions, i);
    check(levels && GetMenuItemCount(levels) == 10 &&
          (GetMenuState(levels, Pin::OpacityBase + 100, MF_BYCOMMAND) & MF_CHECKED), "Missing opacity submenu");
    for (int n = 0; n < 10; ++n) {
        const int percent = 100 - n * 10;
        const int command = int(GetMenuItemID(levels, n));
        check(command == Pin::OpacityBase + percent, "Unexpected opacity item");
        studio.pins.perform(pin, command);
        check(alpha(pin) == (255 * percent + 50) / 100, "Opacity selection did not reach the compositor");
    }
    DestroyMenu(actions);
    const LPARAM cursor = MAKELPARAM(before.left + 32, before.top + 78);
    auto fade = [&](int delta) { SendMessageW(pin, WM_MOUSEWHEEL, MAKEWPARAM(MK_CONTROL, delta), cursor); };
    fade(-WHEEL_DELTA);
    fade(WHEEL_DELTA / 2);
    check(alpha(pin) == 26, "Opacity minimum or fine wheel handling failed");
    fade(WHEEL_DELTA / 2);
    GetWindowRect(pin, &after);
    check(alpha(pin) == 38 && EqualRect(&before, &after), "Ctrl+wheel changed size or missed the 5% step");
    RECT edge{studio.monitor.right - page->w, studio.monitor.bottom - page->h, studio.monitor.right, studio.monitor.bottom};
    auto other = studio.pins.add(page, edge, studio.monitor);
    GetWindowRect(other, &after);
    check(EqualRect(&edge, &after), "An edge pin was moved into the work area");
    check(alpha(other) == 255 && alpha(pin) == 38 && !studio.pins.images.at(other).borderless,
          "Pins shared their appearance");
    DestroyWindow(other);
    SendMessageW(pin, WM_MOUSEWHEEL, MAKEWPARAM(0, WHEEL_DELTA), cursor);
    GetWindowRect(pin, &after);
    check(screen::width(after) > screen::width(before) &&
          std::abs(after.left + after.right - before.left - before.right) <= 1 &&
          std::abs(after.top + after.bottom - before.top - before.bottom) <= 1, "Pin zoom drifted from cursor");
    auto normalImageCopy = studio.pins.copyImage;
    bool copiedOriginal = false;
    studio.pins.copyImage = [&](HWND owner, const screen::Frame &frame) {
        copiedOriginal = owner == pin && frame.size() == page->size() &&
                         !memcmp(frame.pixels(), page->pixels(), page->size());
        return true;
    };
    const bool dispatched = studio.keyboard(pin, 'C', MOD_CONTROL);
    studio.pins.copyImage = std::move(normalImageCopy);
    check(dispatched && copiedOriginal, "Copy included composited opacity or scaling");
    SendMessageW(pin, WM_MBUTTONDOWN, 0, MAKELPARAM(32, 78));
    GetWindowRect(pin, &after);
    check(screen::width(after) == page->w && screen::height(after) == page->h &&
          alpha(pin) == 38, "Middle click did not restore only the original dimensions");
    check(studio.keyboard(pin, VK_OEM_MINUS, 0) && studio.keyboard(pin, '0', 0), "Pin shortcuts failed");
    GetWindowRect(pin, &after);
    check(screen::width(after) == page->w && screen::height(after) == page->h, "Fit shrank a small pin");
    // The editor must not capture the desktop, resample the original or create another pin.
    before = after;
    studio.pins.perform(pin, Pin::Thumbnail);
    GetWindowRect(pin, &after);
    check(screen::width(after) < screen::width(before), "Thumbnail did not shrink");
    studio.pins.perform(pin, Pin::Thumbnail);
    GetWindowRect(pin, &after);
    check(screen::width(after) == screen::width(before), "Thumbnail did not restore size");
    before = after;
    check(studio.keyboard(pin, VK_SPACE, 0), "Space did not open pin editor");
    auto picture = studio.reviewTarget();
    MapWindowPoints(studio.window, nullptr, reinterpret_cast<POINT *>(&picture), 2);
    check(EqualRect(&picture, &before), "Pin editor moved or rescaled the picture");
    check(!IsWindowVisible(pin) && studio.editingPin == pin && studio.marks.active, "Pin editor missing");
    check(primaryAction() == L"应用", "Pin edit should emphasize apply");
    auto tool = [&](const wchar_t *title) {
        auto found = std::find_if(studio.buttons.begin(), studio.buttons.end(),
                                 [&](HWND button) { return ui::text(button) == title; });
        check(found != studio.buttons.end(), "Missing annotation control");
        ui::command(reinterpret_cast<LPARAM>(*found));
    };
    auto draw = [&](int x, int y, int endX, int endY) {
        auto target = studio.reviewTarget();
        auto pt = [&](int sx, int sy) {
            return MAKELPARAM(target.left + screen::width(target) * sx / 100,
                              target.top + screen::height(target) * sy / 100);
        };
        SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, pt(x, y));
        SendMessageW(studio.window, WM_MOUSEMOVE, MK_LBUTTON, pt(endX, endY));
        SendMessageW(studio.window, WM_LBUTTONUP, 0, pt(endX, endY));
    };
    draw(10, 10, 10, 10);
    check(studio.editor && GetFocus() == studio.editor, "Text edit did not receive focus");
    SetWindowTextW(studio.editor, L"项目 T");
    studio.endText();
    auto labeled = studio.selection();
    check(studio.marks.marks.size() == 1 && labeled->size() == page->size() &&
          memcmp(labeled->pixels(), page->pixels(), page->size()), "Text missing from full-size output");
    tool(L"箭头");
    draw(70, 45, 10, 25);
    check(studio.keyboard(studio.window, 'Z', MOD_CONTROL) && studio.marks.marks.size() == 1 &&
          !memcmp(studio.selection()->pixels(), labeled->pixels(), labeled->size()), "Annotation undo failed");
    check(studio.keyboard(studio.window, 'Z', MOD_CONTROL | MOD_SHIFT) && studio.marks.marks.size() == 2,
          "Redo did not restore arrow");
    studio.undoMark();
    for (auto name : {L"直线", L"画笔", L"荧光笔", L"马赛克", L"橡皮擦"}) {
        tool(name);
        draw(5, 5, 90, 65);
        check(studio.marks.marks.size() == 2 && studio.marks.future.empty() && studio.selection()->size() == page->size(),
              "New drawing tool or redo invalidation failed");
        studio.undoMark();
    }
    for (auto name : {L"箭头", L"矩形", L"椭圆"}) {
        tool(name);
        draw(80, 60, 20, 35);
    }
    tool(L"对勾");
    draw(15, 65, 15, 65);
    tool(L"叉号");
    draw(85, 65, 85, 65);
    tool(L"序号");
    draw(30, 70, 30, 70);
    draw(70, 90, 70, 90);
    check(studio.marks.marks.size() == 8 && studio.marks.marks.back().text == L"2", "Number tool failed");
    auto marked = studio.selection();
    check(!memcmp(studio.image->pixels(), page->pixels(), page->size()) &&
          memcmp(marked->pixels(), labeled->pixels(), labeled->size()), "Marks changed source or were not drawn");
    tool(L"应用");
    GetWindowRect(pin, &after);
    check(!studio.active() && studio.pins.images.size() == 1 && IsWindowVisible(pin) &&
          studio.pins.images.at(pin).borderless && EqualRect(&before, &after) && alpha(pin) == 38 &&
          !memcmp(studio.pins.images.at(pin).image->pixels(), marked->pixels(), marked->size()),
          "Applying annotations lost pin state");
    studio.pins.perform(pin, Pin::Annotate);
    check(studio.marks.marks.size() == 8, "Reopened pin lost mark history");
    studio.undoMark();
    check(studio.marks.marks.size() == 7, "Cannot undo earlier edit");
    tool(L"序号");
    draw(30, 60, 30, 60);
    tool(L"取消");
    check(IsWindowVisible(pin) && !memcmp(studio.pins.images.at(pin).image->pixels(), marked->pixels(), marked->size()),
          "Cancel applied unwanted markings");
    studio.pins.perform(pin, Pin::ToggleBorder);
    check(!studio.pins.images.at(pin).borderless, "Cannot restore pin border");
    check(studio.keyboard(pin, 'W', MOD_CONTROL), "Secondary close shortcut failed");
    check(studio.pins.images.empty() && borrowed.expired(), "Closing the pin retained the long image");

    auto card = Pin::textCard(L"贴图测试\n第二行", 1.f);
    check(card && card->w > 32 && card->h > 32, "Clipboard text pin missing");
    studio.begin(screen::Mode::Pin);
    studio.image = page;
    studio.shade.reset();
    SendMessageW(studio.window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(2, 3));
    SendMessageW(studio.window, WM_LBUTTONUP, 0, MAKELPARAM(55, 126));
    check(!studio.active() && !studio.shade && studio.pins.images.size() == 1, "Direct pin did not finish capture");
    pin = studio.pins.images.begin()->first;
    GetWindowRect(pin, &after);
    check(after.left == studio.monitor.left + 2 && after.top == studio.monitor.top + 3 &&
          screen::width(after) == 53 && screen::height(after) == 123, "Direct pin lost odd physical bounds");
    studio.begin(screen::Mode::Window);
    check(IsWindowVisible(pin) && IsWindowVisible(state.window), "Window capture hid the pin or main panel");
    DestroyWindow(studio.window);
    DestroyWindow(pin);

    check(cbn_clear_history(state.core) == CbnSuccess, "Image-history fixture reset failed");
    const auto png = clipboard::encode(saved);
    check(!png.empty(), "Image encoding failed");
    // Exercise the post-write path with synthetic sequences. Keep the
    // listener off throughout the test, even while testing enabled policy.
    state.settings.paused = false;
    state.recordCopy(state.window, "disabled", false);
    state.settings.clipboard = true;
    state.settings.paused = true;
    state.recordCopy(state.window, "paused", false);
    state.settings.paused = false;
    const DWORD previousSequence = clipboard::ownSequence;
    clipboard::ownSequence = 717;
    state.recordCopy(state.window, png, true);
    check(state.seenSequence == 717 && state.skipSequence(717) && !state.skipSequence(718),
          "Screenshot copy failed to suppress its listener echo");
    state.setHistory(true);
    check(state.cards.size() == 1 && state.cards.front()->ocrButton && state.cards.front()->image,
          "History image lacks the OCR action");
    state.setHistory(false);
    state.beginEdit();
    SetWindowTextW(state.editor, L"原草稿");
    // Isolate result handling from model availability and recognition quality.
    ocr.open();
    ocr.result(L"初始结果");
    auto normalCopy = ocr.copyText;
    std::wstring copied;
    ocr.copyText = [&](HWND owner, const std::wstring &content) {
        copied = content;
        ++clipboard::ownSequence;
        state.recordCopy(owner, ui::utf8(content), false);
        return true;
    };
    SendMessageW(ocr.editor, EM_SETSEL, 2, 4);
    ui::command(reinterpret_cast<LPARAM>(ocr.copy));
    check(copied == L"结果" && state.skipSequence(718), "OCR selection copy or suppression failed");
    SendMessageW(ocr.editor, EM_SETSEL, 1, 1);
    SendMessageW(ocr.editor, WM_COPY, 0, 0);
    check(copied == L"初始结果" && state.skipSequence(719), "No selection did not copy the whole result");
    ocr.copyText = std::move(normalCopy);
    clipboard::ownSequence = previousSequence;
    state.settings.paused = true;
    state.setHistory(true);
    check(state.entries.size() == 3, "Unexpected clipboard history after explicit image and OCR copies");
    const std::wstring edited = L"{\\rtf1 纯文本 OCR 😀}";
    ui::setPlainText(ocr.editor, edited);
    ui::command(reinterpret_cast<LPARAM>(ocr.draft));
    check(ocr.window && ui::text(ocr.editor) == edited && ui::text(state.editor) == L"原草稿",
          "OCR overwrote the previous draft or discarded the edited result");
    state.cancelEdit();
    ui::command(reinterpret_cast<LPARAM>(ocr.draft));
    check(!ocr.window && state.adding && state.dirty() && ui::text(state.editor) == edited,
          "Edited OCR output was not transferred as an unsaved plain-text draft");
    state.cancelEdit();
}
