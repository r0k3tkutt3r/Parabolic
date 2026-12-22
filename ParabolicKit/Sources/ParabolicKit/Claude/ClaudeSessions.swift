import Foundation

/// Reads the session files Claude Code keeps, one JSON object per line, for each folder it ran in.
struct ClaudeSessions: Sendable {
    var root = TokenLogs.claudeRoot()

    struct NotFound: Error {}

    /// A line of a session file. Most kinds of line aren't messages and are skipped.
    private struct Line: Decodable {
        struct Message: Decodable {
            struct Block: Decodable {
                let type: String
                let text: String?
            }
            let text: String

            enum CodingKeys: CodingKey { case content }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                if let text = try? fields.decode(String.self, forKey: .content) {
                    self.text = text
                } else {
                    text = try fields.decode([Block].self, forKey: .content).compactMap { $0.type == "text" ? $0.text : nil }
                        .joined(separator: "\n\n")
                }
            }
        }

        let type: String
        let uuid: String?
        let parentUuid: String?
        /// The parent across a compaction, which starts a new chain.
        let logicalParentUuid: String?
        let isSidechain: Bool?
        let isMeta: Bool?
        let isCompactSummary: Bool?
        let cwd: String?
        let entrypoint: String?
        let customTitle: String?
        let aiTitle: String?
        let lastPrompt: String?
        let message: Message?

        var isMessage: Bool { (type == "user" || type == "assistant") && isSidechain != true }

        /// What the user typed. Claude Code writes commands, their output and its own notes as user messages in tags.
        var typed: String? {
            guard type == "user", isMessage, isMeta != true, isCompactSummary != true, let text = message?.text,
                  !text.allSatisfy(\.isWhitespace), !text.hasPrefix("[Request interrupted"),
                  text.prefixMatch(of: /<(command-|local-command-|bash-|task-notification|system-reminder|wake|project_claude_message)/) == nil else { return nil }
            return text
        }
    }

    @concurrent
    func list(in folder: URL) async -> [EarlierConversation] {
        let files = directories(for: folder).flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        let dated = files.filter { $0.pathExtension == "jsonl" }.compactMap { file in
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (file, $0) }
        }
        var found: [EarlierConversation] = []
        for (file, date) in dated.sorted(by: { $0.1 > $1.1 }) {
            guard found.count < CLISessions.limit, !Task.isCancelled else { break }
            guard let title = title(of: file, in: folder) else { continue }
            found.append(EarlierConversation(id: file.deletingPathExtension().lastPathComponent, title: title, date: date))
        }
        return found
    }

    /// nil for a session of another folder, or one that a program ran, as Parabolic does.
    private func title(of file: URL, in folder: URL) -> String? {
        // A session can be tens of megabytes: its start says where it ran, its end what it's called.
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let part = 256 * 1024
        guard let head = try? handle.read(upToCount: part), let size = try? handle.seekToEnd() else { return nil }
        let start = lines(head)
        guard let cwd = start.lazy.compactMap(\.cwd).first, Self.real(cwd) == Self.real(folder.path),
              start.lazy.compactMap(\.entrypoint).first?.hasPrefix("sdk") != true else { return nil }
        var end = start
        if size > part {
            try? handle.seek(toOffset: size - UInt64(part))
            end = (try? handle.readToEnd()).map(lines) ?? []
        }
        let named = end.last { $0.customTitle != nil }?.customTitle ?? end.last { $0.aiTitle != nil }?.aiTitle
        return (named ?? start.lazy.compactMap(\.typed).first ?? end.last { $0.lastPrompt != nil }?.lastPrompt)
            .flatMap(EarlierConversation.title)
    }

    @concurrent
    func read(_ id: String, in folder: URL) async throws -> [AgentEvent] {
        let files = directories(for: folder).map { $0.appending(path: "\(id).jsonl") }
        guard let data = files.lazy.compactMap({ try? Data(contentsOf: $0) }).first else { throw NotFound() }
        let entries = lines(data).filter { $0.uuid != nil }
        // Rewinding in the CLI leaves the dropped messages in the file, so only the last message's own chain counts.
        let byID = Dictionary(entries.map { ($0.uuid!, $0) }) { $1 }
        var chain: [Line] = [], seen: Set<String> = []
        var next = entries.last(where: \.isMessage)
        while let line = next, seen.insert(line.uuid!).inserted {
            chain.append(line)
            next = (line.parentUuid ?? line.logicalParentUuid).flatMap { byID[$0] }
        }

        var events: [AgentEvent] = [], answer: String?, last: String?
        func endTurn() {
            if let last, !events.isEmpty { events.append(.turnCompleted(TurnSummary(finalText: answer ?? "", checkpoint: last))) }
            answer = nil
        }
        for line in chain.reversed() where line.isMessage {
            if let text = line.typed {
                endTurn()
                events.append(.userMessage(id: line.uuid!, text: text))
            } else if line.type == "assistant", let text = line.message?.text, !text.isEmpty {
                events.append(.assistantMessage(id: line.uuid!, text: text))
                answer = text
            }
            last = line.uuid
        }
        endTurn()
        return events
    }

    private func lines(_ data: Data) -> [Line] {
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Line.self, from: $0) }
    }

    /// Claude Code names a folder's directory after its path, with a dash for all but letters and digits,
    /// and cuts a long one short with a hash.
    private func directories(for folder: URL) -> [URL] {
        let name = Self.real(folder.path).replacing(/[^A-Za-z0-9]/, with: "-")
        guard name.count > 200 else { return [root.appending(path: name)] }
        let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(name.prefix(200)) }
    }

    private static func real(_ path: String) -> String { URL(filePath: path).realPath }
}

extension URL {
    /// The path without symlinks, as the CLIs record it.
    var realPath: String {
        guard let resolved = realpath(path, nil) else { return standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
