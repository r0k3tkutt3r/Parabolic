import CoreServices
import Foundation

/// Changes anywhere under some folders, from FSEvents. Each change is reported `latency` after it,
/// together with any that came in the meantime, so a burst of writes is one reload.
public enum FolderWatch {
    public static func changes(under folders: [URL], latency: Duration = .milliseconds(300)) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let box = Unmanaged.passRetained(Box(continuation))
            var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
            let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().continuation.yield()
            }
            let seconds = Double(latency.components.seconds) + Double(latency.components.attoseconds) / 1e18
            guard let stream = FSEventStreamCreate(nil, callback, &context, folders.map(\.path) as CFArray,
                                                   FSEventStreamEventId(kFSEventStreamEventIdSinceNow), seconds,
                                                   FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else {
                box.release()
                continuation.finish()
                return
            }
            let queue = DispatchQueue(label: "FolderWatch")
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
            let handle = StreamHandle(stream)
            continuation.onTermination = { _ in
                queue.async {
                    FSEventStreamStop(handle.stream)
                    FSEventStreamInvalidate(handle.stream)
                    FSEventStreamRelease(handle.stream)
                    box.release()
                }
            }
        }
    }

    private final class Box: Sendable {
        let continuation: AsyncStream<Void>.Continuation
        init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }
    }

    /// The stream is only touched on its own queue.
    private struct StreamHandle: @unchecked Sendable {
        let stream: FSEventStreamRef
        init(_ stream: FSEventStreamRef) { self.stream = stream }
    }
}
