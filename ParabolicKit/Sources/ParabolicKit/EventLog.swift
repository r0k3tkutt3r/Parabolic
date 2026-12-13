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

    /// Skips lines that don't decode, such as a half-written last line from a crash.
    func read() -> [AgentEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(AgentEvent.self, from: $0) }
    }
}
