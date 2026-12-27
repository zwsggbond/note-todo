import AppKit
import Sparkle

// Run in a disposable app bundle, never in the user's installed application.
@MainActor
final class Probe: NSObject, SPUUpdaterDelegate {
    let expected = CommandLine.arguments.dropFirst().first ?? "none"

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        guard expected == "none" else {
            print("FAIL: expected \(expected), but no update was found")
            exit(1)
        }
        print("PASS: Sparkle fetched and parsed the feed; no update is available")
        exit(0)
    }
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard expected == item.versionString else {
            print("FAIL: unexpected version \(item.versionString), expected \(expected)")
            exit(1)
        }
        print("PASS: Sparkle discovered expected version \(item.versionString); no download or installation requested")
        exit(0)
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        guard expected == "error" else {
            print("FAIL: Sparkle check failed: \(error.localizedDescription)")
            exit(1)
        }
        print("PASS: Sparkle rejected the malformed/unavailable feed")
        exit(0)
    }
}
@main
struct FeedCheck {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let probe = Probe()
        let host = Bundle.main
        let driver = SPUStandardUserDriver(hostBundle: host, delegate: nil)
        let updater = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: driver, delegate: probe)
        do {
            try updater.start()
            // Exercise scheduling preferences only in this disposable app's defaults domain.
            updater.automaticallyChecksForUpdates = true
            guard updater.automaticallyChecksForUpdates else { exit(1) }
            updater.automaticallyChecksForUpdates = false
            guard !updater.automaticallyChecksForUpdates else { exit(1) }
            guard !updater.automaticallyDownloadsUpdates else { exit(1) }
            print("PASS: automatic-check switch can be enabled/disabled; silent download remains off")
            updater.checkForUpdateInformation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                print("FAIL: update check timed out")
                exit(1)
            }
            application.run()
        } catch {
            print("FAIL: updater startup: \(error.localizedDescription)")
            exit(1)
        }
    }
}
