import Foundation
import Observation

/// The slash commands in force: the bundled ones under the user's own `slash-commands.json` in
/// Application Support.
@MainActor @Observable
public final class CommandLibrary {
    public private(set) var table = SlashTable.bundled
    /// Why the user's file isn't in use, if it has a mistake.
    public private(set) var problem: String?

    @ObservationIgnored public let file: URL
    @ObservationIgnored private var watch: Task<Void, Never>?

    public init(file: URL = AgentStore.defaultRoot.appending(path: "slash-commands.json")) {
        self.file = file
        reload()
        // The folder, not the file: editors save by putting a new file in the old one's place.
        let folder = file.deletingLastPathComponent(), name = file.lastPathComponent
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let changes = FolderWatch.changes(under: [folder])
        watch = Task { [weak self] in
            for await paths in changes where paths.contains(where: { $0.hasSuffix("/" + name) }) {
                self?.reload()
            }
        }
    }

    isolated deinit { watch?.cancel() }

    /// An edit applies as it is saved. The app also calls this when it comes forward, for a file
    /// that is a link to one kept elsewhere.
    public func reload() {
        var updated = SlashTable.bundled
        problem = nil
        if let json = try? Data(contentsOf: file) {
            do { updated = try updated.merging(json) } catch { problem = Self.describe(error) }
        }
        if updated != table { table = updated }
    }

    /// The user's file, created as an empty list the first time it's wanted.
    public func openable() -> URL {
        if !FileManager.default.fileExists(atPath: file.path) { try? Data("[]\n".utf8).write(to: file) }
        return file
    }

    private static func describe(_ error: any Error) -> String {
        guard case .dataCorrupted(let context)? = error as? DecodingError else {
            return (error as? DecodingError).map { "\($0)" } ?? error.localizedDescription
        }
        let place = context.codingPath.map { $0.intValue.map { "entry \($0 + 1)" } ?? $0.stringValue }
        return (place + [context.debugDescription]).joined(separator: ": ")
    }
}
