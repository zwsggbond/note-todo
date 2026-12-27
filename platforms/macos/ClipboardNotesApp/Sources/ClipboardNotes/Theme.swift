import AppKit

/// Stable identifiers are persisted; display names can change independently.
enum ThemeStyle: String, CaseIterable, Sendable {
    case ocean, wisteria, forest, rose, amber, graphite

    var title: String {
        switch self {
        case .ocean: return "海蓝 · 清新明快"
        case .wisteria: return "紫藤 · 柔和雅致"
        case .forest: return "森林 · 自然沉静"
        case .rose: return "玫瑰 · 温暖细腻"
        case .amber: return "琥珀 · 纸感暖色"
        case .graphite: return "石墨 · 简约专注"
        }
    }

    @MainActor
    func swatch(selected: Bool) -> NSImage {
        NSImage(size: NSSize(width: 34, height: 34), flipped: false) { rect in
            let tint = Theme.color(hex: self.palette(dark: false).accent)
            tint.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill()
            if selected {
                tint.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 1.5
                ring.stroke()
                NSColor.white.setStroke()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: 11.5, y: 17))
                tick.line(to: NSPoint(x: 15.5, y: 13))
                tick.line(to: NSPoint(x: 22.5, y: 21.5))
                tick.lineWidth = 2.3
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                tick.stroke()
            }
            return true
        }
    }

    fileprivate func palette(dark: Bool) -> ThemePalette {
        switch (self, dark) {
        case (.ocean, false):
            return ThemePalette(0x0766C7, 0x219DB5, 0xEFF5FD, 0xFFFFFF, 0xCCDCE7, 0xA5BDCE, 0xE1F0FA, 0xEAF4FB)
        case (.ocean, true):
            return ThemePalette(0x61BDF6, 0x5DD5DF, 0x151E30, 0x273248, 0x3C4C5D, 0x596C7F, 0x26465E, 0x303F50)
        case (.wisteria, false):
            return ThemePalette(0x7651B8, 0xAE70C4, 0xF6F2FA, 0xFFFCFF, 0xDED3EA, 0xBEB0CE, 0xEDE3FA, 0xF0E9F8)
        case (.wisteria, true):
            return ThemePalette(0xC4A3F6, 0xE0A1DF, 0x25212E, 0x312B3D, 0x4A405A, 0x6C5E80, 0x4A3862, 0x40354F)
        case (.forest, false):
            return ThemePalette(0x28754C, 0x658438, 0xF1F6EF, 0xFCFEFA, 0xD0DDCC, 0xA4BCA5, 0xDFEFDC, 0xE8F1E4)
        case (.forest, true):
            return ThemePalette(0x81CF9C, 0xBCD58B, 0x1F2822, 0x29372D, 0x405746, 0x5B7862, 0x304F3A, 0x344739)
        case (.rose, false):
            return ThemePalette(0xAC4266, 0xBD7250, 0xFBF2F4, 0xFFFCFD, 0xEAD2DA, 0xCCA9B6, 0xF8E0E9, 0xFAE9EF)
        case (.rose, true):
            return ThemePalette(0xF2A0BB, 0xEFB398, 0x2C2228, 0x3D2C34, 0x5D414D, 0x805C6B, 0x633A4B, 0x503540)
        case (.amber, false):
            return ThemePalette(0x89590E, 0xB47627, 0xFAF5E9, 0xFFFCF4, 0xE4D8BB, 0xC5B38A, 0xF4E7C4, 0xF7EED7)
        case (.amber, true):
            return ThemePalette(0xEAC17D, 0xE8A16B, 0x2B261D, 0x393125, 0x584B36, 0x796749, 0x59462A, 0x4B3E2B)
        case (.graphite, false):
            return ThemePalette(0x535D6C, 0x7A8595, 0xF3F4F5, 0xFFFFFF, 0xD7DADF, 0xB6BDC7, 0xE5E9EF, 0xECEFF3)
        case (.graphite, true):
            return ThemePalette(0xC0CBD9, 0xE1E6EF, 0x202226, 0x2C2F35, 0x444A54, 0x626B79, 0x414B59, 0x393F49)
        }
    }
}

private struct ThemePalette {
    let accent, warm, background, elevated, border, strong, soft, hover: UInt32

    init(_ accent: UInt32, _ warm: UInt32, _ background: UInt32, _ elevated: UInt32,
         _ border: UInt32, _ strong: UInt32, _ soft: UInt32, _ hover: UInt32) {
        self.accent = accent; self.warm = warm
        self.background = background; self.elevated = elevated
        self.border = border; self.strong = strong; self.soft = soft; self.hover = hover
    }
}

/// Semantic colors stay dynamic for AppKit text, icons and attributed strings.
/// Layer colors are resolved separately under the owning view's appearance.
enum Theme {
    static let accent = adaptive { $0.accent }
    static let accentWarm = adaptive { $0.warm }
    // AppKit keeps selected segment labels white in both appearances.
    static let navigationAccent = NSColor(name: nil) { _ in
        color(hex: AppSettings.shared.themeStyle.palette(dark: false).accent)
    }
    static let background = adaptive { $0.background }
    static let elevated = adaptive { $0.elevated }
    static let border = adaptive { $0.border }
    static let borderStrong = adaptive { $0.strong }
    static let accentSoft = adaptive { $0.soft }
    static let hoverHighlight = adaptive { $0.hover }
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x242631)
    static let textPrimary = adaptive(light: 0x242631, dark: 0xF5F3F7)
    static let textSecondary = adaptive(light: 0x555B68, dark: 0xD1CCD7)
    static let textTertiary = adaptive(light: 0x606672, dark: 0xC1B9C9)
    static let radiusItem: CGFloat = 16
    static let panelRadius: CGFloat = 26

    static let rim = adaptive(light: 0xFFFFFF, dark: 0xA8BBDC).withAlphaComponent(0.52)
    static let glassCard = elevated.withAlphaComponent(0.76)
    static let glassHover = elevated.withAlphaComponent(0.94)

    @MainActor
    static var solidSurfaces: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ||
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static let cardGap: CGFloat = 10
    static let controlRadius: CGFloat = 9
    static let pageInset: CGFloat = 16

    @MainActor
    static func styleCard(_ view: NSView, border: NSColor = Theme.rim) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radiusItem
        view.layer?.cornerCurve = .continuous
        view.layer?.setThemeSurface(glassCard)
        view.layer?.borderWidth = 0.75
        view.layer?.setThemeBorder(border)
    }

    @MainActor
    static func styleToolbarButton(_ button: NSButton) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.focusRingType = .exterior
        button.contentTintColor = textSecondary
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        button.wantsLayer = true
        button.layer?.cornerRadius = controlRadius
        button.layer?.cornerCurve = .continuous
    }

    @MainActor
    static func styleEmptyAction(_ button: NSButton) {
        styleToolbarButton(button)
        button.layer?.setThemeBackground(accentSoft)
        button.contentTintColor = accent
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 108).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    @MainActor
    static func styleNavigation(_ control: NSSegmentedControl) {
        control.segmentStyle = .rounded
        control.controlSize = .large
        control.font = .systemFont(ofSize: 13, weight: .medium)
        control.selectedSegmentBezelColor = navigationAccent
        #if compiler(>=6.2)
        if #available(macOS 26, *) { control.borderShape = .capsule }
        #endif
    }

    @MainActor
    static func toolbarGroup(_ buttons: [NSButton]) -> NSStackView {
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.spacing = 2
        row.edgeInsets = NSEdgeInsets(top: 2, left: 3, bottom: 2, right: 3)
        row.translatesAutoresizingMaskIntoConstraints = false
        for button in buttons {
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            button.layer?.cornerRadius = 16
        }
        styleCard(row)
        row.layer?.cornerRadius = 18
        return row
    }

    @MainActor
    static func setSymbols(_ symbols: [String], on control: NSSegmentedControl) {
        for (index, name) in symbols.prefix(control.segmentCount).enumerated() {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            control.setImage(image, forSegment: index)
        }
    }

    static let noteColors: [(key: String, title: String, tint: NSColor)] = [
        ("yellow", "黄色", color(hex: 0xFFAD21)),
        ("blue", "蓝色", color(hex: 0x4397FF)),
        ("green", "绿色", color(hex: 0x33BD8E)),
        ("pink", "粉色", color(hex: 0xFA7594)),
    ]

    static func paper(tint: NSColor, hovered: Bool = false) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let palette = AppSettings.shared.themeStyle.palette(dark: dark)
            let base = color(hex: palette.elevated)
            let paper = base.blended(withFraction: dark ? 0.16 : 0.26, of: tint) ?? base
            return paper.withAlphaComponent(hovered ? 0.94 : 0.76)
        }
    }

    /// Animate the presentation layer only. Layout and input targets stay live.
    @MainActor
    static func reveal(_ view: NSView) {
        guard view.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.65
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = view.isFlipped ? 4 : -4
        slide.toValue = 0
        slide.duration = 0.21
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        let transition = CAAnimationGroup()
        transition.animations = [fade, slide]
        transition.duration = slide.duration
        view.layer?.add(transition, forKey: "contentReveal")
    }

    @MainActor
    static func stroke(_ color: NSColor) -> CGColor {
        (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? borderStrong : color).cgColor
    }

    private static func adaptive(_ value: @escaping @Sendable (ThemePalette) -> UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return color(hex: value(AppSettings.shared.themeStyle.palette(dark: dark)))
        }
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            color(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        }
    }

    fileprivate static func color(hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Notification.Name {
    static let themeChanged = Notification.Name("appearance.themeChanged")
}

/// Weak layer keys avoid retaining discarded cards. Rebinding replaces the previous
/// color, so a theme change also preserves the current hover/selection state.
@MainActor
private final class ThemeLayerColors {
    static let bindings = NSMapTable<CALayer, ThemeLayerColors>.weakToStrongObjects()
    var background: NSColor?
    var isSurface = false
    var border: NSColor?
    var gradient: [NSColor]?

    static func binding(for layer: CALayer) -> ThemeLayerColors {
        if let binding = bindings.object(forKey: layer) { return binding }
        let binding = ThemeLayerColors()
        bindings.setObject(binding, forKey: layer)
        return binding
    }

    func resolved(_ color: NSColor) -> CGColor {
        isSurface && Theme.solidSurfaces ? color.withAlphaComponent(1).cgColor : color.cgColor
    }

    func apply(to layer: CALayer) {
        layer.removeAnimation(forKey: "surfaceFeedback")
        if let background { layer.backgroundColor = resolved(background) }
        if let border { layer.borderColor = Theme.stroke(border) }
        if let gradient, let layer = layer as? CAGradientLayer {
            layer.colors = gradient.map(\.cgColor)
        }
    }
}

@MainActor
extension CALayer {
    func setThemeSurface(_ color: NSColor, animated: Bool = false) {
        setThemeBackground(color, animated: animated, isSurface: true)
    }

    func setThemeBackground(_ color: NSColor, animated: Bool = false, isSurface: Bool = false) {
        let previous = presentation()?.backgroundColor ?? backgroundColor
        removeAnimation(forKey: "surfaceFeedback")
        let binding = ThemeLayerColors.binding(for: self)
        binding.background = color
        binding.isSurface = isSurface
        backgroundColor = binding.resolved(color)
        if animated, let previous, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = previous
            fade.toValue = backgroundColor
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            add(fade, forKey: "surfaceFeedback")
        }
    }

    func setThemeBorder(_ color: NSColor) {
        ThemeLayerColors.binding(for: self).border = color
        borderColor = Theme.stroke(color)
    }

    func setThemeGradient(_ colors: [NSColor]) {
        ThemeLayerColors.binding(for: self).gradient = colors
        (self as? CAGradientLayer)?.colors = colors.map(\.cgColor)
    }
}

/// Refresh in place: switching themes never rebuilds editors or loses focus,
/// search text, scroll position, or unsaved note contents.
class ThemeRootView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observeTheme()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeTheme()
    }

    private func observeTheme() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshTheme),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTheme), name: .themeChanged, object: nil)
    }

    private var refreshScheduled = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // AppKit notifies ancestors before all descendants inherit the new appearance.
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refreshTheme()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTheme()
    }

    @objc func refreshTheme() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        refreshColors(in: self)
        CATransaction.commit()
    }

    private func refreshColors(in view: NSView) {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let layer = view.layer { refreshLayer(layer) }
            // Reassign to invalidate AppKit's cached drawing without replacing controls.
            if let field = view as? NSTextField, let color = field.textColor { field.textColor = color }
            if let button = view as? NSButton, let color = button.contentTintColor { button.contentTintColor = color }
            if let segments = view as? NSSegmentedControl, let tint = segments.selectedSegmentBezelColor {
                segments.selectedSegmentBezelColor = tint
            }
            if let button = view as? NSButton, let tint = button.bezelColor { button.bezelColor = tint }
            if let text = view as? NSTextView {
                if let color = text.textColor { text.textColor = color }
                let background = text.backgroundColor
                text.backgroundColor = background
            }
            if let table = view as? NSTableView {
                let background = table.backgroundColor
                table.backgroundColor = background
            }
            view.needsDisplay = true
        }
        for child in view.subviews { refreshColors(in: child) }
    }

    private func refreshLayer(_ layer: CALayer) {
        ThemeLayerColors.bindings.object(forKey: layer)?.apply(to: layer)
        for child in layer.sublayers ?? [] where !(child.delegate is NSView) { refreshLayer(child) }
    }
}

/// Edge reveal must keep keyboard focus in the previous app. AppKit normally
/// grays out the selection in that case, even when the panel is fully visible.
final class PanelNavigation: NSSegmentedControl {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isEnabled, selectedSegment >= 0, selectedSegment < segmentCount,
              !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return }
        // Under compression AppKit can enlarge just the longest segment.
        // Let it draw its own selection rather than overlap neighboring labels.
        if segmentDistribution == .fillEqually && bounds.width < intrinsicContentSize.width { return }
        let index = selectedSegment
        let track = alignmentRect(forFrame: frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        // Main tabs have explicit widths. Category and history tabs share the track equally.
        func segmentWidth(_ i: Int) -> CGFloat {
            let fixed = self.width(forSegment: i)
            return fixed > 0 ? fixed : track.width / CGFloat(segmentCount)
        }
        let leading = (0..<index).reduce(CGFloat.zero) { $0 + segmentWidth($1) }
        let width = segmentWidth(index)
        let x = userInterfaceLayoutDirection == .rightToLeft ? track.maxX - leading - width : track.minX + leading
        let rect = NSRect(x: x, y: track.minY, width: width, height: track.height)
        Theme.navigationAccent.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        let label = NSAttributedString(string: label(forSegment: index) ?? "", attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
        ])
        let size = label.size()
        let icon = image(forSegment: index)?.withSymbolConfiguration(.init(paletteColors: [.white]))
        let spacing = icon.map { $0.size.width + 4 } ?? 0
        let start = round(rect.midX - (size.width + spacing) / 2)
        if let icon {
            icon.draw(at: NSPoint(x: start, y: round(rect.midY - icon.size.height / 2)),
                      from: .zero, operation: .sourceOver, fraction: 1)
        }
        label.draw(at: NSPoint(x: start + spacing, y: round(rect.midY - size.height / 2)))
    }
}

/// Translucent tint over the live blur. Each row is a left, middle and right
/// color stop. Core Animation interpolates between stops as the window resizes.
private enum SkyTint {
    static let light = image([
        0xDDE5FF, 0xD3E5FF, 0xC4DFFF,
        0xEDECF9, 0xE4EBFF, 0xE0E8FF,
        0xFFEEE9, 0xFFE5EE, 0xF7ECF8,
        0xFFE7DD, 0xF5DCEF, 0xD9DDF9,
        0xFCD7E1, 0xE8D5F1, 0xCCD7FB,
        0xFCDDE9, 0xE1E0FB, 0xD5E1FC,
        0xEFE1F3, 0xD6E2FC, 0xD6E5FC
    ])
    static let dark = image([
        0x53617D, 0x4A5C80, 0x425782,
        0x596174, 0x535D78, 0x505879,
        0x625E63, 0x695863, 0x57505E,
        0x68595F, 0x604F6B, 0x444462,
        0x655263, 0x534B67, 0x363E5B,
        0x635569, 0x474C68, 0x333E59,
        0x50536B, 0x394967, 0x2D3A54
    ])

    private static func image(_ stops: [UInt32]) -> CGImage {
        let pixels = stops.map(\.bigEndian)
        let data = pixels.withUnsafeBytes { Data($0) }
        return CGImage(width: 3, height: pixels.count / 3, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: 12, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: CGDataProvider(data: data as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }
}

/// A single system backdrop for the whole window. Keep text and controls outside
/// the effect view so vibrancy cannot recolor the user's notes.
class GlassPanelView: ThemeRootView {
    private let backdrop: NSView = {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = Theme.panelRadius
            glass.contentView = NSView()
            return glass
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        return effect
    }()
    private let wash = CAGradientLayer()
    private let sky = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Theme.panelRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        backdrop.identifier = NSUserInterfaceItemIdentifier("panel-material")
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)
        let tint = NSView(frame: bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        wash.startPoint = CGPoint(x: 0, y: 1)
        wash.endPoint = CGPoint(x: 1, y: 0)
        wash.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        wash.frame = tint.bounds
        tint.layer?.addSublayer(wash)
        sky.name = "sky-tint"
        sky.frame = wash.bounds
        sky.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        // Stretch between texel centers so colors reach both edges without flat strips.
        sky.contentsRect = CGRect(x: 0.5 / 3, y: 0.5 / 7, width: 2.0 / 3, height: 6.0 / 7)
        sky.magnificationFilter = .linear
        wash.addSublayer(sky)
        addSubview(tint)
        refreshTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func refreshTheme() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let solid = Theme.solidSurfaces
        backdrop.isHidden = solid
        wash.isHidden = solid
        layer?.setThemeBackground(solid ? Theme.background : .clear)
        layer?.setThemeBorder(solid ? Theme.borderStrong : Theme.rim)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sky.isHidden = AppSettings.shared.themeStyle != .ocean
        sky.contents = dark ? SkyTint.dark : SkyTint.light
        sky.opacity = dark ? 0.74 : 0.84
        wash.setThemeGradient([Theme.accentSoft.withAlphaComponent(dark ? 0.70 : 0.57),
                               Theme.background.withAlphaComponent(dark ? 0.55 : 0.36),
                               Theme.background.withAlphaComponent(dark ? 0.78 : 0.65)])
        super.refreshTheme()
    }
}
