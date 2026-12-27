import AppKit

@main
struct ThemeChecks {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "appearance.theme")
        defer {
            if let original { defaults.set(original, forKey: "appearance.theme") }
            else { defaults.removeObject(forKey: "appearance.theme") }
        }
        defaults.removeObject(forKey: "appearance.theme")
        precondition(AppSettings.shared.themeStyle == .ocean)
        defaults.set("unknown-future-theme", forKey: "appearance.theme")
        precondition(AppSettings.shared.themeStyle == .ocean)

        let root = ThemeRootView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        root.wantsLayer = true
        root.layer!.setThemeBackground(Theme.elevated)
        root.layer!.setThemeBorder(Theme.border.withAlphaComponent(0.5))
        let hovered = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        hovered.wantsLayer = true
        hovered.layer!.setThemeBackground(Theme.hoverHighlight)
        root.addSubview(hovered)
        let gradient = CAGradientLayer()
        gradient.setThemeGradient([Theme.accentWarm, Theme.accent])
        root.layer!.addSublayer(gradient)
        let editor = NSTextView(frame: NSRect(x: 50, y: 0, width: 200, height: 100))
        editor.string = "未保存的主题测试草稿"
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        root.addSubview(editor)
        let navigation = NSSegmentedControl(labels: ["便签", "剪贴板"], trackingMode: .selectOne, target: nil, action: nil)
        Theme.styleNavigation(navigation)
        navigation.selectedSegment = 0
        root.addSubview(navigation)
        let glass = GlassPanelView(frame: root.bounds)
        let sky = glass.subviews.compactMap { $0.layer?.sublayers }.flatMap { $0 }
            .flatMap { $0.sublayers ?? [] }.first { $0.name == "sky-tint" }!
        var lightTint: CGImage?
        let cachedAccent = Theme.accent
        var accents = Set<String>()
        var minimumContrast = Double.infinity
        for style in ThemeStyle.allCases {
            AppSettings.shared.themeStyle = style
            precondition(defaults.string(forKey: "appearance.theme") == style.rawValue)
            precondition(AppSettings.shared.themeStyle == style)
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                root.appearance = NSAppearance(named: appearanceName)
                glass.appearance = root.appearance
                NotificationCenter.default.post(name: .themeChanged, object: nil)
                root.effectiveAppearance.performAsCurrentDrawingAppearance {
                    precondition(sky.superlayer?.isHidden == Theme.solidSurfaces)
                    precondition(sky.isHidden == (style != .ocean))
                    if style == .ocean {
                        let image = sky.contents as! CGImage
                        precondition(image.width == 3 && image.height == 7 && sky.opacity > 0 && sky.opacity < 1)
                        if appearanceName == .aqua { lightTint = image }
                        else { precondition(lightTint !== image) }
                    }
                    precondition(root.layer!.backgroundColor == Theme.elevated.cgColor)
                    let expectedStroke = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                        ? Theme.borderStrong : Theme.border.withAlphaComponent(0.5)
                    precondition(root.layer!.borderColor == expectedStroke.cgColor)
                    precondition(hovered.layer!.backgroundColor == Theme.hoverHighlight.cgColor)
                    precondition((gradient.colors as! [CGColor]) == [Theme.accentWarm.cgColor, Theme.accent.cgColor])
                    precondition(cachedAccent.cgColor == Theme.accent.cgColor)
                    accents.insert(String(describing: cachedAccent.cgColor))
                    for foreground in [Theme.textPrimary, Theme.textSecondary, Theme.textTertiary, Theme.accent] {
                        for background in [Theme.background, Theme.elevated, Theme.hoverHighlight, Theme.accentSoft] {
                            let ratio = contrast(foreground, background)
                            minimumContrast = min(minimumContrast, ratio)
                            precondition(ratio >= 4.5, "Low contrast: \(style) \(appearanceName): \(ratio)")
                        }
                    }
                    for (_, _, color) in Theme.noteColors {
                        for hover in [false, true] {
                            let paper = Theme.paper(tint: color, hovered: hover)
                            precondition(contrast(Theme.textPrimary, paper) >= 4.5)
                            precondition(contrast(Theme.textSecondary, paper) >= 3)
                        }
                    }
                    precondition(contrast(Theme.onAccent, Theme.accent) >= 4.5)
                    let navigationContrast = contrast(.white, navigation.selectedSegmentBezelColor!)
                    precondition(navigationContrast >= 4.5,
                                 "AppKit selected navigation labels require white-text contrast: \(style) \(appearanceName)")
                    minimumContrast = min(minimumContrast, navigationContrast)
                }
                precondition(editor.string == "未保存的主题测试草稿")
                precondition(editor.selectedRange() == NSRange(location: 2, length: 3))
            }
        }
        // A system appearance change can notify a root before its children update.
        // Exercise a real window without sending the app's explicit theme notification.
        let panel = NSPanel(contentRect: root.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        root.appearance = nil
        panel.contentView = root
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            panel.appearance = NSAppearance(named: appearance)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            hovered.effectiveAppearance.performAsCurrentDrawingAppearance {
                precondition(hovered.layer?.backgroundColor == Theme.hoverHighlight.cgColor,
                             "Descendant retained the preceding window appearance")
            }
        }
        precondition(accents.count == 12, "Cached dynamic colors did not update")
        print("PASS: 6 themes × 2 appearances; persistence/fallback, live layers, alpha borders, hover, gradients, cached colors, draft/selection preserved. Minimum text contrast: \(String(format: "%.2f", minimumContrast)):1")
    }

    static func contrast(_ foreground: NSColor, _ background: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let rgb = color.usingColorSpace(.sRGB)!
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { value in
                let v = Double(value)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
        }
        let a = luminance(foreground), b = luminance(background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
