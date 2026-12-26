import Foundation

/// One agent's persisted events, one JSON object per line.
struct EventLog: Sendable {
    let url: URL

    func append(_ event: AgentEvent) { append(contentsOf: [event]) }

    func append(contentsOf events: [AgentEvent]) {
        guard !events.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = Data()
        for event in events {
            guard let encoded = try? encoder.encode(event) else { continue }
            line.append(encoded)
            line.append(0x0A)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }

    /// Skips lines that don't decode, such as a half-written last line from a crash. An event saved as
    /// unknown is read again, since the parsers may know it now; `folder` shortens the paths it names.
    func read(folder: String? = nil) -> [AgentEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).flatMap { line -> [AgentEvent] in
            guard let event = try? decoder.decode(AgentEvent.self, from: line) else { return [] }
            guard case .unknown(_, let raw) = event else { return [event] }
            return Self.reread(raw, folder: folder) ?? [event]
        }
    }

    /// nil when the line is still not understood.
    private static func reread(_ raw: String, folder: String?) -> [AgentEvent]? {
        let events: [AgentEvent]
        if let line = CodexLine(raw), line.method != nil {
            var parser = CodexEventParser(folder: folder)
            events = parser.parse(line)
        } else {
            var parser = ClaudeEventParser()
            events = parser.parse(line: raw)
        }
        if events.contains(where: { if case .unknown = $0 { true } else { false } }) { return nil }
        // A fresh parser can't know where the turn stood, and the old log lacks the subagent's end.
        return events.filter {
            switch $0 {
            case .status, .subagent: false
            default: true
            }
        }
    }
}
