"""Cross-platform contract checks against actual macOS source, not copied expected colors."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
MAC = ROOT / "platforms/macos/ClipboardNotesApp/Sources/ClipboardNotes"
WIN = ROOT / "platforms/windows/src"


class MacParity(unittest.TestCase):
    def test_panel_pin_is_temporary_and_owned_by_the_presentation(self):
        panel = (MAC / "NotchPanel.swift").read_text(encoding="utf-8")
        content = (MAC / "NotchContentViewController.swift").read_text(encoding="utf-8")
        source = (WIN / "main.cpp").read_text(encoding="utf-8")
        self.assertIn('private(set) var isPinned = false', panel)
        self.assertIn('updateUIActive = false, pinned = false', source)
        for settings_view in [(MAC / 'SettingsView.swift').read_text(encoding="utf-8"), source.split('void App::buildSettings()')[1].split('void App::layoutSettings()')[0]]:
            self.assertNotIn('主面板始终置顶', settings_view)
        helper = source.split('void App::applyPanelLevel()')[1].split('\n}')[0]
        self.assertIn('pinned && !updateUIActive', helper)
        self.assertNotIn('settings.alwaysOnTop', helper)
        self.assertNotIn('AppSettings.shared.panelAlwaysOnTop', panel)
        self.assertIn('!panel.allowsAutomaticHide', (ROOT / 'platforms/macos/Tests/PanelPresentationChecks.swift').read_text(encoding="utf-8"))
        self.assertIn('performDrag(with: event)', content)
        self.assertIn('app->pinned && !app->inSettings', source)
        self.assertIn('return HTCAPTION', source)
        self.assertIn('setPinned(false)', panel.split('func hide()')[1])
        self.assertIn('setPinned(false)', source.split('void App::hide()')[1].split('void App::fade')[0])
        for label in ('固定面板', '取消固定', '鼠标离开不收起'):
            self.assertIn(label, source)
            self.assertIn(label, content)
        self.assertIn('SetWindowPos(quick, HWND_TOPMOST', source)

    def test_editable_delay_contract(self):
        swift = (MAC / 'Settings.swift').read_text(encoding="utf-8")
        settings = (WIN / 'settings.h').read_text(encoding="utf-8")
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        self.assertIn('minimumPanelDelay = 0.0', swift)
        self.assertIn('maximumPanelDelay = 10.0', swift)
        self.assertIn('revealDelay = 180, hideDelay = 300', settings)
        for key, default in [('RevealDelay', 180), ('HideDelay', 300)]:
            self.assertIn(f'get(L"{key}", {default}), 0, 10000)', settings)
        self.assertIn('stepper.increment = 0.05', (MAC / 'SettingsView.swift').read_text(encoding="utf-8"))
        for label in ('展开延迟', '收起延迟'):
            self.assertIn(f'delayControl(L"{label}"', source)
        delay = source.split('auto delayControl =')[1].split('int hoverControlsStart')[0]
        self.assertNotIn('ES_NUMBER', delay)
        self.assertNotIn('UDS_SETBUDDYINT', delay)
        self.assertIn('UPDOWN_CLASSW', delay)
        self.assertIn('L"秒"', delay)
        self.assertIn('spinChanges[spin]', delay)
        self.assertIn('panel_delay::step', delay)
        self.assertIn('settings.edgeRevealActive() && settings.autoHide', source)
        proc = source.split('LRESULT CALLBACK settingsProc(HWND w')[1].split('LRESULT CALLBACK quickProc')[0]
        self.assertIn('UDN_DELTAPOS', proc)
        self.assertIn('return TRUE', proc)
        self.assertIn('EN_KILLFOCUS', proc)

    def test_updater_temporarily_suppresses_panel_level(self):
        updater = (WIN / 'updater.h').read_text(encoding="utf-8")
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        self.assertIn('win_sparkle_set_did_find_update_callback', updater)
        self.assertIn('win_sparkle_set_update_dismissed_callback', updater)
        self.assertIn('SendMessageTimeoutW(target, Lifecycle', updater)
        check = updater.split('inline void check()')[1].split('inline void tick')[0]
        self.assertLess(check.index('begin(Event::ManualBegin)'), check.index('win_sparkle_check_update_with_ui'))
        resume = source.split('case updates::Resume:')[1].split('case updates::Shutdown:')[0]
        self.assertNotIn('updateUIActive = false', resume)
        self.assertIn('case updates::Lifecycle:', source)
        self.assertIn('app->updateUIActive = app->updateLifecycle.gate()', source)
        ui_test = source.split('void runUITest(')[1]
        for message in ('Default panel unexpectedly topmost', 'Update UI gate raised panel',
                        'Delay spin changed settings scroll'):
            self.assertIn(message, ui_test)

    def test_delay_spin_preserves_win32_arrow_direction(self):
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        delay = source.split('auto delayControl =')[1].split('int hoverControlsStart')[0]
        self.assertIn('UDM_SETRANGE32, 0, 10000', delay)
        # UDN_DELTAPOS defines positive deltas for Up and negative for Down.
        forwarded = re.search(r'spinChanges\[spin\].*?commit\(([^)]+)\)', delay)[1]
        self.assertEqual(forwarded, 'delta', 'Do not invert the native Up/Down delta')
        ui_test = source.split('void runUITest(')[1]
        directions = re.findall(r'delta.iDelta = (-?\d+);.*?check\(state.settings.revealDelay == (\d+)',
                                ui_test, re.S)
        self.assertEqual(directions[:2], [('1', '230'), ('-1', '180')])
        self.assertIn('Delay up arrow did not increase by 0.05 seconds', ui_test)
        self.assertIn('Delay down arrow did not decrease by 0.05 seconds', ui_test)

    def test_updater_lifecycle_notifications_share_synchronous_ordering(self):
        updater = (WIN / 'updater.h').read_text(encoding="utf-8")
        for callback, event in [('found', 'Found'), ('notFound', 'NotFound'), ('error', 'Error'),
                                ('cancelled', 'Cancelled'), ('dismissed', 'Dismissed')]:
            self.assertTrue(f'inline void __cdecl {callback}()' in updater, f'Missing {callback} lifecycle callback')
            body = updater.split(f'inline void __cdecl {callback}()')[1].split('}')[0]
            self.assertIn(f'notify(Event::{event})', body)
        notify = updater.split('inline void notify(')[1].split('inline bool begin(')[0] if 'inline void notify(' in updater else ''
        self.assertIn('SendMessageTimeoutW', notify)
        self.assertIn('SMTO_ABORTIFHUNG | SMTO_BLOCK, 5000', notify)
        self.assertIn('PostMessageW(target, Lifecycle, 0, 0)', notify)
        source = (WIN / 'main.cpp').read_text(encoding="utf-8").split('void runUITest(')[1]
        self.assertIn('Old checking dismissal released the found update gate', source)
        self.assertIn('Update dismissal did not restore topmost preference', source)

    def test_update_checks_are_host_scheduled_single_flight(self):
        updater = (WIN / 'updater.h').read_text(encoding="utf-8")
        automatic_values = re.findall(r'win_sparkle_set_automatic_check_for_updates\(([^)]+)\)', updater)
        self.assertEqual(automatic_values, ['0'])
        self.assertLess(updater.index('win_sparkle_set_automatic_check_for_updates(0)'),
                        updater.index('win_sparkle_init()'))
        self.assertIn('win_sparkle_set_did_not_find_update_callback(notFound)', updater)
        self.assertIn('win_sparkle_set_update_cancelled_callback(cancelled)', updater)
        self.assertIn('win_sparkle_get_last_check_time()', updater)
        self.assertIn('begin(Event::AutoBegin)', updater)
        self.assertIn('win_sparkle_check_update_without_ui()', updater)
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        self.assertIn('UpdateTimer = 8', source)
        self.assertIn('SetTimer(state.window, UpdateTimer, 60 * 60 * 1000', source)
        self.assertIn('if (!app->testing) updates::tick(app->settings.updateChecks)', source)

    def test_update_events_survive_failed_wakeups(self):
        updater = (WIN / 'updater.h').read_text(encoding="utf-8")
        self.assertTrue('pending.push(event, generation)' in updater, 'SDK events must persist before sending a wakeup')
        notify = updater.split('inline void notify(')[1].split('inline bool begin(')[0]
        self.assertLess(notify.index('pending.epoch()'), notify.index('owner.load()'))
        self.assertLess(notify.index('pending.push(event, generation)'), notify.index('SendMessageTimeoutW('))
        self.assertNotIn('pending.clear()', notify)
        self.assertIn('if (!SendMessageTimeoutW(', notify)
        self.assertIn('PostMessageW(target, Lifecycle, 0, 0)', notify)
        self.assertNotIn('static_cast<WPARAM>(event)', notify)
        self.assertIn('std::atomic<HWND> owner', updater)
        self.assertIn('pending.wait(ticket', notify)
        begin = updater.split('inline bool begin(')[1].split('inline int __cdecl canShutdown')[0]
        self.assertIn('SendMessageW(target, Lifecycle, static_cast<WPARAM>(event), 1)', begin)
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        handler = source.split('case updates::Lifecycle:')[1].split('case updates::Resume:')[0]
        self.assertLess(handler.index('updates::transport().pending.drain()'), handler.index('if (b)'))
        self.assertIn('transition(static_cast<update_lifecycle::Event>(a))', handler)
        self.assertLess(handler.index('app->applyPanelLevel()'), handler.index('updates::transport().pending.acknowledge('))
        main_proc = source.split('LRESULT CALLBACK mainProc(HWND w')[1].split('void runUITest(')[0]
        destroy = main_proc.split('case WM_DESTROY:')[1]
        self.assertLess(destroy.index('updates::detach()'), destroy.index('PostQuitMessage'))
        stop = updater.split('inline void stop()')[1]
        self.assertLess(stop.index('detach()'), stop.index('win_sparkle_cleanup()'))

    def test_update_transport_outlives_cpp_static_destruction(self):
        updater = (WIN / 'updater.h').read_text(encoding="utf-8")
        self.assertNotRegex(updater, r'inline\s+(?:update_lifecycle::PendingEvents\s+pending|std::atomic<HWND>\s+owner)')
        self.assertIn('struct Transport', updater)
        self.assertIn('inline Transport &transport()', updater)
        self.assertIn('static auto *const instance = new Transport', updater)
        self.assertIn('does not join', updater)
        self.assertNotIn('delete instance', updater)
        self.assertNotRegex(updater, r'inline\s+std::wstring\s+installDirectory')
        main = (WIN / 'main.cpp').read_text(encoding="utf-8")
        self.assertNotRegex(main, r'updates::(?:owner|pending)\b')

    def test_delay_enter_uses_the_real_message_preprocessor(self):
        source = (WIN / 'main.cpp').read_text(encoding="utf-8")
        self.assertIn('settingsFields.clear()', source)
        self.assertIn('settingsFields.push_back(field)', source)
        self.assertIn('bool App::commitSettingsEnter(', source)
        helper = source.split('bool App::commitSettingsEnter(')[1].split('void App::buildSettings()')[0]
        for guard in ('WM_KEYDOWN', 'VK_RETURN', 'imeComposing', 'ctrlDown', 'altDown',
                      'IsWindowEnabled', 'IsWindowVisible', 'settingsFields', 'auto action = found->second'):
            self.assertIn(guard, helper)
        loop = source.split('while ((received = GetMessageW(')[1]
        self.assertLess(loop.index('state.commitSettingsEnter('), loop.index('IsDialogMessageW('))
        self.assertIn('Delay Enter did not commit or preserve focus', source)
        self.assertIn('Delay Enter consumed IME/modifier/non-target input', source)

    def test_reveal_positions_match_mac(self):
        swift = (MAC / "Settings.swift").read_text(encoding="utf-8").split("enum RevealPosition")[1].split("/// 应用设置")[0]
        expected = [(float(x), 1 - float(y)) for x, y in
                    re.findall(r"CGPoint\(x: ([0-9.]+), y: ([0-9.]+)\)", swift)]
        actual = [(float(x), float(y)) for x, y in
                  re.findall(r"\{([0-9.]+),\s*([0-9.]+)\}", (WIN / "reveal_geometry.h").read_text(encoding="utf-8"))]
        self.assertEqual(len(expected), 9)
        self.assertEqual(actual, expected)
        labels = re.findall(r'"([^"\n]+)"', swift.split("var title: String")[1].split("var anchor:")[0])
        windows = re.split(r'combo\(\s*L"唤起位置"', (WIN / "main.cpp").read_text(encoding="utf-8"))[1].split('settings.revealPosition')[0]
        self.assertEqual(re.findall(r'L"([^"\n]+)"', windows), labels[:8])
        fixed = re.split(r'combo\(\s*L"固定位置"', (WIN / "main.cpp").read_text(encoding="utf-8"))[1].split('settings.fixedPosition')[0]
        self.assertEqual(re.findall(r'L"([^"\n]+)"', fixed), labels)

    def test_display_modes_and_defaults_match(self):
        swift = (MAC / "Settings.swift").read_text(encoding="utf-8")
        windows = (WIN / "settings.h").read_text(encoding="utf-8")
        labels = re.findall(r'"([^"\n]+)"', swift.split('enum PanelDisplayMode')[1].split('/// Stable')[0])
        combo = (WIN / "main.cpp").read_text(encoding="utf-8").split('combo(L"展示方式"')[1].split('static_cast<int>')[0]
        self.assertEqual(re.findall(r'L"([^"\n]+)"', combo), labels)
        self.assertIn('as? Bool ?? true', swift.split('var topRevealEnabled')[1])
        self.assertIn('topReveal = get(L"TopReveal", 1)', windows)
        self.assertIn('get(L"DisplayMode", 0)', windows)
        self.assertIn('get(L"FixedPosition", 8)', windows)

    def test_all_twelve_palettes_match_mac_in_order(self):
        source = (MAC / "Theme.swift").read_text(encoding="utf-8")
        expected = [re.findall(r"0x[0-9A-F]{6}", row)
                    for row in re.findall(r"return ThemePalette\(([^)]+)\)", source)]
        actual = [re.findall(r"0x[0-9A-F]{6}", row)
                  for row in re.findall(r"\{(0x[^}]+)\}", (WIN / "theme.h").read_text(encoding="utf-8"))]
        self.assertEqual(len(expected), 12)
        self.assertEqual(actual, expected)

    def test_sky_tint_matches_both_appearances(self):
        mac = (MAC / "Theme.swift").read_text(encoding="utf-8")
        win = (WIN / "theme.h").read_text(encoding="utf-8")
        for style in ("light", "dark"):
            source = mac.split(f"static let {style} = image([")[1].split("])")[0]
            native = win.split(f"sky{style.title()}")[1].split("}};")[0]
            stops = re.findall(r"0x[0-9A-F]{6}", source)
            self.assertEqual(len(stops), 21)
            self.assertEqual(stops, re.findall(r"0x[0-9A-F]{6}", native))

    def test_paper_names_and_tints_match_mac_and_storage(self):
        expected = re.findall(r'\("([a-z]+)", "([^"]+)", color\(hex: (0x[0-9A-F]{6})\)\)',
                              (MAC / "Theme.swift").read_text(encoding="utf-8"))
        actual = re.findall(r'\{"([a-z]+)", L"([^"]+)", (0x[0-9A-F]{6})\}', (WIN / "main.cpp").read_text(encoding="utf-8"))
        validation = (ROOT / "core/src/storage.rs").read_text(encoding="utf-8").split("matches!(color,", 1)[1].split(")", 1)[0]
        self.assertEqual(len(expected), 4)
        self.assertEqual(actual, expected)
        self.assertEqual({key for key, _, _ in expected}, set(re.findall(r'"([a-z]+)"', validation)))

    def test_history_scopes_and_card_spacing(self):
        header = (WIN / "theme.h").read_text(encoding="utf-8")
        theme = (MAC / "Theme.swift").read_text(encoding="utf-8")
        for name in ("cardGap", "pageInset", "controlRadius"):
            expected = re.search(rf"{name}: CGFloat = (\d+)", theme)[1]
            self.assertEqual(re.search(rf"{name} = (\d+)", header)[1], expected)
        swift = (MAC / "RustCore.swift").read_text(encoding="utf-8")
        win = (WIN / "main.cpp").read_text(encoding="utf-8")
        for name in ("cbn_visit_history", "cbn_visit_unstarred", "cbn_visit_favorites"):
            self.assertIn(name + "(", swift)
            self.assertIn(name + "(", win)
        self.assertNotIn("cbn_visit_history(", win.split("bool App::loadEntries(")[1].split("void App::rebuildCards")[0])

    def test_note_actions_and_glass_settings(self):
        win = (WIN / "main.cpp").read_text(encoding="utf-8")
        mac = (MAC / "NotchContentViewController.swift").read_text(encoding="utf-8")
        menu = mac.split("func makeColorMenu()")[1].split("return menu")[0]
        context = win.split("case WM_CONTEXTMENU: {")[1].split("case WM_NCDESTROY:")[0]
        mac_card = mac.split("class NoteCardView:")[1].split("private func actionButton")[0]
        win_card = win.split("struct Card {")[1].split("int measure(")[0]
        for label in ("复制全文", "编辑便签", "删除便签", "便签颜色"):
            self.assertIn(label, mac_card)
            self.assertIn(label, win_card)
        self.assertIn("Theme.noteColors", menu)
        self.assertIn("papers[i].name", context)
        self.assertIn("!trackingCardMenu", win)
        self.assertIn("!trackingNoteMenu", (MAC / "NotchPanel.swift").read_text(encoding="utf-8"))
        self.assertIn("ThemeStyle.allCases.enumerated()", (MAC / "SettingsView.swift").read_text(encoding="utf-8"))
        self.assertIn("std::size(visual::themeNames)", win)

    def test_presets_match_mac(self):
        expected = re.findall(r'\("(?:简约|标准|舒适|宽大|最大)", (\d+), (\d+)\)',
                              (MAC / "SettingsView.swift").read_text(encoding="utf-8"))
        actual = re.findall(r"\{(\d+),\s*(\d+)\}", (WIN / "theme.h").read_text(encoding="utf-8"))
        self.assertEqual(len(expected), 5)
        self.assertEqual(actual, expected)

    def test_default_panel_dimensions_and_radii(self):
        settings = (MAC / "Settings.swift").read_text(encoding="utf-8")
        header = (WIN / "theme.h").read_text(encoding="utf-8")
        for name in ("Width", "Height"):
            expected = re.search(r"var notePanel" + name + r".*?else \{ return (\d+) \}", settings, re.S)[1]
            actual = re.search(r"panel" + name + r" = (\d+)", header)[1]
            self.assertEqual(actual, expected)
        expected = re.search(r"radiusItem: CGFloat = (\d+)", (MAC / "Theme.swift").read_text(encoding="utf-8"))[1]
        self.assertEqual(re.search(r"cardRadius = (\d+)", header)[1], expected)
        radius = re.search(r"panelRadius: CGFloat = (\d+)", (MAC / "Theme.swift").read_text(encoding="utf-8"))[1]
        self.assertIn("panelRadius = " + radius, header)


if __name__ == "__main__":
    unittest.main()
