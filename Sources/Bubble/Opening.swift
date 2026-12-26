import AppKit

/// An app that still has to start can take seconds, and macOS would then put it in front in the middle of a word. So such an app
/// starts in the background, and comes to the front in a second step, after `Typing` was asked again.
@MainActor enum Opening {
    static func hasToStart(_ app: URL?) -> Bool {
        guard let path = app?.standardizedFileURL.path else { return false }
        return !NSWorkspace.shared.runningApplications.contains { $0.isFinishedLaunching && $0.bundleURL?.standardizedFileURL.path == path }
    }

    /// The same as a click on its icon in the Dock. Opens nothing a second time.
    static func forward(_ app: URL, _ done: @escaping @Sendable (NSRunningApplication?, Error?) -> Void) {
        let how = NSWorkspace.OpenConfiguration()
        how.activates = true   // Only after Typing.shared was asked, see Tests/typing/run.sh
        NSWorkspace.shared.openApplication(at: app, configuration: how, completionHandler: done)
    }
}
