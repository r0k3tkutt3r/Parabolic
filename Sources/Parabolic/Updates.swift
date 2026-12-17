import Sparkle
import SwiftUI

/// Owns the Sparkle updater. It holds its delegate, because the controller keeps only a weak reference.
@Observable
final class Updates: NSObject, SPUUpdaterDelegate {
    private(set) var canCheck = false
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var controller: SPUStandardUpdaterController!

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let canCheck = change.newValue ?? false
            MainActor.assumeIsolated { self?.canCheck = canCheck }
        }
    }

    func check() { controller.checkForUpdates(nil) }

    #if DEBUG
    /// A `make run` build is unsigned and newer than any release, so it must never update itself.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updatesInBackground { throw CocoaError(.userCancelled) }
    }
    #endif
}

struct CheckForUpdatesCommand: View {
    let updates: Updates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
    }
}
