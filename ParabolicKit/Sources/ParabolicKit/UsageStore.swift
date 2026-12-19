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
    public private(set) var readings: [HarnessKind: UsageReading] = [:]
    /// Harnesses that stopped a turn on a limit, and when that limit resets. A reading can lag the
    /// limit by half a minute, so it alone would call such a harness free.
    @ObservationIgnored private var blocks: [HarnessKind: Date] = [:]
    @ObservationIgnored private let file: URL

    private struct Snapshot: Codable {
        var readings: [HarnessKind: UsageReading]
        var blocks: [HarnessKind: Date]
    }

    init(file: URL) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file) else { return }
        if let saved = try? decoder.decode(Snapshot.self, from: data) {
            readings = saved.readings
            blocks = saved.blocks
        } else {
            // Before failover, the file was the readings alone.
            readings = (try? decoder.decode([HarnessKind: UsageReading].self, from: data)) ?? [:]
        }
    }

    func record(_ windows: [RateLimitWindow], from harness: HarnessKind, at date: Date = .now) {
        readings[harness] = UsageReading(windows: windows, readAt: date)
        save()
    }

    /// When the harness has room again; nil when it has some now.
    func blockedUntil(_ harness: HarnessKind, now: Date = .now) -> Date? {
        // Every full window has to reset.
        let full = liveWindows(harness, now: now).filter(\.isLimited).map { $0.resetsAt ?? now + Failover.retryInterval }
        return full.max() ?? blocks[harness].flatMap { $0 > now ? $0 : nil }
    }

    /// The harness stopped a turn on a limit. The nearly full windows of the last reading say which.
    func limitReached(_ harness: HarnessKind, now: Date = .now) {
        guard blockedUntil(harness, now: now) == nil else { return }
        let nearlyFull = liveWindows(harness, now: now).filter { $0.utilization >= 0.9 }
        let fullest = nearlyFull.max { $0.utilization < $1.utilization }
        block(harness, until: fullest?.resetsAt ?? now + Failover.retryInterval)
    }

    func block(_ harness: HarnessKind, until reset: Date) {
        blocks[harness] = reset
        save()
    }

    /// The harness finished a turn, so it does have room.
    func unblock(_ harness: HarnessKind) {
        guard blocks.removeValue(forKey: harness) != nil else { return }
        save()
    }

    /// The windows that say anything about the whole account now.
    private func liveWindows(_ harness: HarnessKind, now: Date) -> [RateLimitWindow] {
        (readings[harness]?.windows ?? []).filter { !$0.hasReset(by: now) && $0.coversOneModel != true }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(Snapshot(readings: readings, blocks: blocks)).write(to: file, options: .atomic)
    }
}
