import Foundation
import Observation

/// Stops the Mac from idling to sleep for as long as `isNeeded` says so. The display can still
/// sleep, and closing the lid still sleeps the Mac.
@MainActor @Observable
public final class KeepAwake {
    public private(set) var isHeld = false
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private let reason: String
    @ObservationIgnored private let isNeeded: @MainActor () -> Bool

    /// `reason` is the name `pmset -g assertions` lists. `isNeeded` is asked again whenever
    /// something observable it read changes.
    public init(reason: String = "Agents are working", while isNeeded: @escaping @MainActor () -> Bool) {
        self.reason = reason
        self.isNeeded = isNeeded
        follow()
    }

    private func follow() {
        let needed = withObservationTracking(isNeeded) { [weak self] in
            // onChange runs before the new value lands, so read it a turn later.
            Task { @MainActor in self?.follow() }
        }
        guard needed != isHeld else { return }
        if needed {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: reason)
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        isHeld = needed
    }
}
