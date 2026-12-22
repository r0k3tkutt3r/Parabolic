import Foundation
import Observation

/// Stops the Mac from idling to sleep for as long as `isNeeded` says so. The display can still
/// sleep unless `keepsDisplayOn` says otherwise, and closing the lid still sleeps the Mac.
@MainActor @Observable
public final class KeepAwake {
    private enum Hold { case system, systemAndDisplay }

    public var isHeld: Bool { hold != nil }
    private var hold: Hold?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private let reason: String
    @ObservationIgnored private let isNeeded: @MainActor () -> Bool
    @ObservationIgnored private let keepsDisplayOn: @MainActor () -> Bool

    /// `reason` is the name `pmset -g assertions` lists. Both closures are asked again
    /// whenever something observable they read changes.
    public init(reason: String = "Agents are working", while isNeeded: @escaping @MainActor () -> Bool,
                keepsDisplayOn: @escaping @MainActor () -> Bool = { false }) {
        self.reason = reason
        self.isNeeded = isNeeded
        self.keepsDisplayOn = keepsDisplayOn
        follow()
    }

    private func follow() {
        let needed: Hold? = withObservationTracking {
            isNeeded() ? (keepsDisplayOn() ? .systemAndDisplay : .system) : nil
        } onChange: { [weak self] in
            // onChange runs before the new value lands, so read it a turn later.
            Task { @MainActor in self?.follow() }
        }
        guard needed != hold else { return }
        let previous = activity
        activity = needed.map {
            ProcessInfo.processInfo.beginActivity(
                options: $0 == .system ? .idleSystemSleepDisabled : [.idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                reason: reason)
        }
        // Only now, so a switch between the two never leaves the Mac free to sleep.
        if let previous { ProcessInfo.processInfo.endActivity(previous) }
        hold = needed
    }
}
