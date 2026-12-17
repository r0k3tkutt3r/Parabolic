import Foundation

/// A file to scroll to in the diff pane that shows its folder.
public struct ChangeReveal: Equatable, Sendable {
    public let folder: URL
    /// Relative to the folder.
    public let path: String
    /// Asking for the same file again scrolls to it again.
    let serial: UUID
}

extension AgentStore {
    /// Shows or hides the changes in an agent's folder beside it.
    public func toggleChanges(of agent: AgentID) {
        guard let folder = session(agent)?.folder else { return }
        arrange { $0.toggle(.diff(folder: folder), beside: agent) }
    }

    /// Opens the changes in an agent's folder beside it, scrolled to a file. False when every pane is in use.
    @discardableResult
    public func showChange(at path: String, by agent: AgentID) -> Bool {
        guard let folder = session(agent)?.folder else { return false }
        var opened = false
        arrange { opened = $0.open(.diff(folder: folder), beside: agent) }
        guard opened else { return false }
        revealedChange = ChangeReveal(folder: folder, path: Self.relative(path, to: folder), serial: UUID())
        return true
    }

    /// A harness's path, absolute or relative to the folder, as the diff names it. Links are
    /// resolved on both sides: a folder in /tmp is reported in /private/tmp.
    static func relative(_ path: String, to folder: URL) -> String {
        let file = canonical(path.hasPrefix("/") ? URL(filePath: path) : folder.appending(path: path))
        let base = canonical(folder)
        return file.hasPrefix(base + "/") ? String(file.dropFirst(base.count + 1)) : file
    }

    /// The real path of the deepest folder that exists, then the rest as given, since a deleted
    /// file has no links left to resolve.
    private static func canonical(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.path != "/", realpath(existing.path, nil) == nil {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        guard let real = realpath(existing.path, nil) else { return url.path }
        defer { free(real) }
        return rest.reduce(URL(filePath: String(cString: real))) { $0.appending(path: $1) }.path
    }
}

extension ToolCall {
    /// The files an editing call writes, as the harness named them.
    public var editedPaths: [String] {
        guard activity == .editing, let input else { return [] }
        if case .array(let changes) = input { return changes.compactMap { $0["path"]?.string } }
        return [input["file_path"]?.string ?? input["notebook_path"]?.string].compactMap(\.self)
    }
}
