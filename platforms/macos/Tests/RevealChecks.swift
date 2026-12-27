import Foundation

@main
struct RevealChecks {
    static func main() {
        let defaults = UserDefaults.standard
        let key = "panel.revealPosition"
        let keys = [key, "panel.displayMode", "panel.fixedPosition", "panel.topReveal",
                    "panel.alwaysOnTop", "panel.topRevealDelay", "panel.topHideDelay"]
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, original) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let settings = AppSettings.shared
        precondition(!settings.panelAlwaysOnTop, "The main panel must default to normal window level")
        for enabled in [true, false] {
            settings.panelAlwaysOnTop = enabled
            precondition(settings.panelAlwaysOnTop == enabled)
            precondition(defaults.object(forKey: "panel.alwaysOnTop") as? Bool == enabled)
        }
        precondition(settings.topRevealDelay == 0.18 && settings.topHideDelay == 0.30)
        settings.topRevealDelay = 0.27
        settings.topHideDelay = 2.35
        precondition(settings.topRevealDelay == 0.27 && settings.topHideDelay == 2.35)
        precondition(defaults.double(forKey: "panel.topRevealDelay") == 0.27)
        precondition(defaults.double(forKey: "panel.topHideDelay") == 2.35)
        for (requested, expected) in [(0.0, 0.0), (10.0, 10.0), (-1.0, 0.0), (11.0, 10.0)] {
            settings.topRevealDelay = requested
            settings.topHideDelay = requested
            precondition(settings.topRevealDelay == expected && settings.topHideDelay == expected)
            defaults.set(requested, forKey: "panel.topRevealDelay")
            defaults.set(requested, forKey: "panel.topHideDelay")
            precondition(settings.topRevealDelay == expected && settings.topHideDelay == expected)
        }
        for invalid in [Double.nan, .infinity, -.infinity] {
            settings.topRevealDelay = invalid
            settings.topHideDelay = invalid
            precondition(settings.topRevealDelay == 0.18 && settings.topHideDelay == 0.30)
            defaults.set(invalid, forKey: "panel.topRevealDelay")
            defaults.set(invalid, forKey: "panel.topHideDelay")
            precondition(settings.topRevealDelay == 0.18 && settings.topHideDelay == 0.30)
        }
        for invalid in ["0.27", true, [0.27]] as [Any] {
            defaults.set(invalid, forKey: "panel.topRevealDelay")
            defaults.set(invalid, forKey: "panel.topHideDelay")
            precondition(settings.topRevealDelay == 0.18 && settings.topHideDelay == 0.30)
        }
        precondition(settings.panelDisplayMode == .edge && settings.edgeRevealActive)
        precondition(settings.fixedPosition == .center)
        defaults.set(99, forKey: "panel.displayMode")
        defaults.set(99, forKey: "panel.fixedPosition")
        precondition(settings.panelDisplayMode == .edge && settings.fixedPosition == .center)
        // A saved legacy opt-out must survive both mode changes and reloads.
        defaults.set(false, forKey: "panel.topReveal")
        settings.panelDisplayMode = .fixed
        precondition(!settings.edgeRevealActive && !settings.topRevealEnabled)
        settings.panelDisplayMode = .edge
        precondition(!settings.edgeRevealActive)
        settings.topRevealEnabled = true
        settings.panelDisplayMode = .fixed
        precondition(!settings.edgeRevealActive && settings.topRevealEnabled)
        settings.panelDisplayMode = .edge
        precondition(settings.edgeRevealActive)
        defaults.removeObject(forKey: key)
        precondition(AppSettings.shared.revealPosition == .top)
        defaults.set(99, forKey: key)
        precondition(AppSettings.shared.revealPosition == .top)
        defaults.set(8, forKey: key)
        precondition(settings.revealPosition == .top)
        let screen = CGRect(x: -1920, y: -900, width: 1920, height: 1080)
        for position in RevealPosition.allCases {
            settings.fixedPosition = position
            precondition(settings.fixedPosition == position)
            settings.revealPosition = position
            precondition(settings.revealPosition == (position == .center ? .top : position))
            for other in RevealPosition.allCases {
                let point = CGPoint(x: screen.minX + screen.width * other.anchor.x,
                                    y: screen.minY + screen.height * other.anchor.y)
                precondition(position.contains(point, in: screen, span: 240) == (position == other && position != .center))
            }
            precondition(!position.contains(CGPoint(x: screen.midX, y: screen.midY), in: screen, span: 240))
            precondition(!position.contains(CGPoint(x: screen.minX - 1, y: screen.maxY), in: screen, span: 240))
            for size in [CGSize(width: 404, height: 600), CGSize(width: 600, height: 900)] {
                for area in [screen, CGRect(x: 40, y: 30, width: 300, height: 200)] {
                    let frame = position.panelFrame(in: area, size: size)
                    precondition(area.contains(frame))
                    precondition(frame.width <= size.width && frame.height <= size.height)
                    if position.anchor.x == 0 { precondition(frame.minX == area.minX) }
                    if position.anchor.x == 1 { precondition(frame.maxX == area.maxX) }
                    if position.anchor.y == 0 { precondition(frame.minY == area.minY) }
                    if position.anchor.y == 1 { precondition(frame.maxY == area.maxY) }
                    if position.anchor.x == 0.5 { precondition(frame.midX == area.midX) }
                    if position.anchor.y == 0.5 { precondition(frame.midY == area.midY) }
                }
            }
        }
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        precondition(RevealPosition.topLeft.contains(CGPoint(x: 100, y: 790), in: area, span: 240))
        precondition(RevealPosition.topLeft.contains(CGPoint(x: 10, y: 700), in: area, span: 240))
        precondition(!RevealPosition.topLeft.contains(CGPoint(x: 100, y: 700), in: area, span: 240))
        precondition(RevealPosition.top.contains(CGPoint(x: 500, y: 770), in: area, span: 240, topDepth: 32))
        precondition(RevealPosition.edgePositions.count == 8 && RevealPosition.allCases.count == 9)
        print("PASS: panel level defaults/persistence, bounded custom delays, exclusive modes, legacy settings/defaults, nine display positions, eight edge triggers and screen bounds")
    }
}
