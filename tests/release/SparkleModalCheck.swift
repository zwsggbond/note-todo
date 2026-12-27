import AppKit
import Sparkle

/// Exercises production AppUpdater with a status-bar panel and real Sparkle UI.
@main
@MainActor
struct SparkleModalCheck {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 500, height: 400),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        let draft = NSTextField(string: "unsaved fixture draft")
        panel.contentView = draft
        panel.orderFrontRegardless()
        let updater = AppUpdater.shared
        var alerts = 0
        var awaitingRestoration = false
        var ticks = 0
        // A common-mode timer continues during NSAlert.runModal. A deadlocked
        // main thread or an obscured dialog makes this test fail or time out.
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                ticks += 1
                if let modal = app.modalWindow, updater.isShowingModalAlert {
                    guard panel.level.rawValue < modal.level.rawValue else {
                        fputs("FAIL: panel obscures Sparkle alert\n", stderr)
                        exit(1)
                    }
                    guard draft.stringValue == "unsaved fixture draft", panel.isVisible else {
                        fputs("FAIL: panel/draft changed\n", stderr)
                        exit(1)
                    }
                    alerts += 1
                    awaitingRestoration = true
                    app.stopModal(withCode: .alertFirstButtonReturn)
                    modal.orderOut(nil)
                } else if awaitingRestoration && !updater.isShowingModalAlert {
                    guard panel.level == .statusBar else {
                        fputs("FAIL: panel level not restored\n", stderr)
                        exit(1)
                    }
                    awaitingRestoration = false
                    if alerts == 2 {
                        print("PASS: two real Sparkle alerts, responsive modal loop, panel layering restored, draft preserved")
                        exit(0)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        updater.checkForUpdates(nil)
                    }
                }
                if ticks > 250 {
                    fputs("FAIL: modal check timed out\n", stderr)
                    exit(1)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        DispatchQueue.main.async { updater.checkForUpdates(nil) }
        app.run()
    }
}
