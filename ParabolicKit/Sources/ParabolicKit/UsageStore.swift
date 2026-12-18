import Foundation
import Observation

/// A harness's usage limits, and when it reported them.
public struct UsageReading: Hashable, Codable, Sendable {
    public let windows: [RateLimitWindow]
    public let readAt: Date
    public init(windows: [RateLimitWindow], readAt: Date) { self.windows = windows; self.readAt = readAt }
}

/// The account's usage limits. They belong to the account rather than an agent, so there is one
/// reading per harness, whichever agent it came through. Kept in `usage.json` across launches.
@MainActor @Observable
public final class UsageStore {
    public private(set) var readings: [HarnessKind: UsageReading]
    @ObservationIgnored private let file: URL

    init(file: URL) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        readings = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([HarnessKind: UsageReading].self, from: $0) } ?? [:]
    }

    func record(_ windows: [RateLimitWindow], from harness: HarnessKind, at date: Date = .now) {
        readings[harness] = UsageReading(windows: windows, readAt: date)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(readings).write(to: file, options: .atomic)
    }
}
