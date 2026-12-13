import AppKit
import Sparkle

/// Sparkle, checking the feed in Info.plist and installing updates on its own. Nil for builds without a feed and in fixture mode.
@MainActor
enum Updates {
    static let controller: SPUStandardUpdaterController? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard TestHooks.fixture == nil, info["SUFeedURL"] != nil, info["SUPublicEDKey"] != nil else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    static func checkNow() {
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }
}
