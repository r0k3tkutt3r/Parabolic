import Darwin
import Foundation

/// Lets one copy of Parabolic at a time use the shared data. The kernel lets go of it when the copy
/// that holds it ends, however it ends.
public final class DataLock: Sendable {
    private let descriptor: Int32

    /// nil if another copy still holds it after `patience`, which gives one that is quitting time to finish.
    public init?(root: URL = AgentStore.defaultRoot, patience: Duration = .seconds(2)) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Closed on exec, or an agent that outlives the app would hold it too.
        descriptor = open(root.appending(path: "lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        let deadline = ContinuousClock.now + patience
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            // A folder that can't be written is the store's to report, not a second copy.
            guard errno == EWOULDBLOCK || errno == EINTR else { return }
            guard ContinuousClock.now < deadline else { return nil }
            usleep(50_000)
        }
    }

    deinit { close(descriptor) }
}
