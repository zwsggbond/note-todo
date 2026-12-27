import AppKit
import Sparkle

/// Sparkle owns scheduling, native prompts, signature validation and replacement.
@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()
    // A source build has its own identity and must never install a community release.
    let isAvailable = Bundle.main.bundleIdentifier != "com.clipboardnotes.dev"
        && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    private var controller: SPUStandardUpdaterController?
    private var loweredWindows: [(NSWindow, NSWindow.Level)] = []
    private(set) var isShowingModalAlert = false

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? isAvailable }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    func start() {
        guard isAvailable, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: self, userDriverDelegate: self)
    }

    func standardUserDriverWillShowModalAlert() {
        guard !isShowingModalAlert else { return }
        isShowingModalAlert = true
        // Status-bar panels otherwise cover Sparkle's blocking NSAlert. Keep
        // their contents/drafts intact while putting the modal above them.
        loweredWindows = NSApp.windows.compactMap { window in
            guard window.level.rawValue > NSWindow.Level.normal.rawValue else { return nil }
            let previousLevel = window.level
            window.level = .normal
            return (window, previousLevel)
        }
        NotificationCenter.default.post(name: Notification.Name("ClipboardNotes.panelAlwaysOnTopSettingChanged"),
                                        object: nil, userInfo: ["modalActive": true])
        NSApp.activate(ignoringOtherApps: true)
    }

    func standardUserDriverDidShowModalAlert() {
        // Sparkle calls this after runModal returns, including error alerts.
        for (window, level) in loweredWindows {
            window.level = level
        }
        loweredWindows.removeAll()
        isShowingModalAlert = false
        // Main panels use their current pin state, including panels that started at normal level.
        NotificationCenter.default.post(name: Notification.Name("ClipboardNotes.panelAlwaysOnTopSettingChanged"),
                                        object: nil, userInfo: ["modalActive": false])
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        let configured = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        #if arch(x86_64)
        return configured?.replacingOccurrences(of: "macos-arm64.xml", with: "macos-x86_64.xml")
        #else
        return configured
        #endif
    }

    @objc func checkForUpdates(_ sender: Any?) {
        start()
        controller?.checkForUpdates(sender)
    }
}
