import AppKit
import ParabolicKit

/// Two copies would write over each other's agents, so a second one shows the first and quits. That
/// is settled here, before the app's own state reads anything.
@main
enum Main {
    private static var lock: DataLock?

    static func main() {
        lock = DataLock()
        guard lock != nil else { return showFirstCopy() }
        ParabolicApp.main()
    }

    private static func showFirstCopy() {
        let first = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first { $0 != .current }
        guard let first else { return }
        guard let app = first.bundleURL, app != Bundle.main.bundleURL else {
            first.activate()
            return
        }
        // Opening it again also brings back a window that was closed.
        let opened = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in opened.signal() }
        _ = opened.wait(timeout: .now() + 5)
    }
}
