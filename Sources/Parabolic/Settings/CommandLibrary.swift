import Foundation
import Observation
import ParabolicKit

/// The slash commands in force: the bundled ones under the user's own `slash-commands.json` in
/// Application Support.
@MainActor @Observable
final class CommandLibrary {
    private(set) var table = SlashTable.bundled
    /// Why the user's file isn't in use, if it has a mistake.
    private(set) var problem: String?

    @ObservationIgnored let file: URL

    init(file: URL = AgentStore.defaultRoot.appending(path: "slash-commands.json")) {
        self.file = file
        reload()
    }

    /// Called when the app comes forward, so an edit in another editor applies on the way back.
    func reload() {
        var updated = SlashTable.bundled
        problem = nil
        if let json = try? Data(contentsOf: file) {
            do { updated = try updated.merging(json) } catch { problem = Self.describe(error) }
        }
        if updated != table { table = updated }
    }

    /// The user's file, created as an empty list the first time it's wanted.
    func openable() -> URL {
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
