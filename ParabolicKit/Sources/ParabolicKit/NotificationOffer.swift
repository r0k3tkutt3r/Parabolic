/// Whether macOS lets Parabolic post notifications.
public enum NotificationAccess: Sendable {
    /// Nobody has been asked yet.
    case undetermined
    case denied
    case allowed
}

/// The one-time suggestion to turn notifications on, made when there is first something to be told
/// about: an agent working while the person may be elsewhere.
public struct NotificationOffer: Equatable, Sendable {
    public private(set) var isShowing: Bool

    public init(isShowing: Bool = false) {
        self.isShowing = isShowing
    }

    /// Once up it stays until it's answered or dismissed, so it can't vanish as it's being read.
    /// `access` is nil until macOS has said.
    public mutating func update(access: NotificationAccess?, working: Bool, dismissed: Bool) {
        isShowing = access == .undetermined && !dismissed && (isShowing || working)
    }
}
