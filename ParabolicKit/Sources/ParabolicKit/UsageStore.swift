import Foundation
import Observation

/// A harness's usage limits, and when it reported them.
public struct UsageReading: Hashable, Codable, Sendable {
    public let windows: [RateLimitWindow]
    public let readAt: Date
    public init(windows: [RateLimitWindow], readAt: Date) { self.windows = windows; self.readAt = readAt }
}

/// Whether usage limits read as how much is gone or how much remains.
public enum LimitDisplay: String, Codable, CaseIterable, Sendable {
    case used, left

    /// The number to show for a window this full, from 0 to 1.
    public func share(ofUsed used: Double) -> Double { self == .used ? used : max(1 - used, 0) }
}

extension RateLimitWindow {
    /// How full a window gets before the app warns about it.
    public static let nearLimit = 0.8

    /// From 0 to 1; nil once the window has reset, because nothing read since says how much is used.
    public func used(at date: Date) -> Double? { hasReset(by: date) ? nil : utilization }

    public func isNearLimit(at date: Date) -> Bool { (used(at: date) ?? 0) >= Self.nearLimit }

    /// What the meter shows, and VoiceOver says, for the window.
    public func usageText(at date: Date, as display: LimitDisplay) -> String {
        guard let used = used(at: date) else { return "Reset, awaiting update" }
        return "\(display.share(ofUsed: used).formatted(.percent.precision(.fractionLength(0)))) \(display.rawValue)"
    }

    /// When the window starts over, such as "resets 8:40 PM"; nil when that isn't known or has passed.
    public func resetText(at now: Date) -> String? {
        guard let resetsAt, !hasReset(by: now) else { return nil }
        if Calendar.current.isDate(resetsAt, inSameDayAs: now) { return "resets \(resetsAt.formatted(date: .omitted, time: .shortened))" }
        // Within a week, a weekday names one day.
        if resetsAt.timeIntervalSince(now) < 6 * 24 * 3600 {
            return "resets \(resetsAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        }
        return "resets \(resetsAt.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// Usage in one line, for when the meters are folded away.
public struct UsageSummary: Equatable, Sendable {
    public let text: String
    /// The text is about a window that is nearly used up.
    public let isWarning: Bool

    public init(readings: [HarnessKind: UsageReading], tokensToday: Int, showing display: LimitDisplay = .used,
                now: Date = .now) {
        let windows = HarnessKind.allCases.flatMap { kind in (readings[kind]?.windows ?? []).map { (kind: kind, window: $0) } }
        let percent = { (used: Double) in display.share(ofUsed: used).formatted(.percent.precision(.fractionLength(0))) }
        let fullest = windows.filter { $0.window.isNearLimit(at: now) }.max { $0.window.utilization < $1.window.utilization }
        isWarning = fullest != nil
        if let (kind, window) = fullest {
            text = display == .used
                ? "\(kind.displayName) \(window.title) at \(percent(window.utilization))"
                : "\(kind.displayName) \(window.title) \(percent(window.utilization)) left"
        } else if !windows.isEmpty {
            let line = HarnessKind.allCases.compactMap { kind in
                let own = windows.filter { $0.kind == kind }
                guard !own.isEmpty else { return nil }
                let used = own.compactMap { $0.window.used(at: now) }.max()
                return "\(kind.displayName) \(used.map(percent) ?? "reset")"
            }.joined(separator: " · ")
            // Said once for the whole line; a bare percentage reads as used.
            let saysLeft = display == .left && windows.contains { $0.window.used(at: now) != nil }
            text = saysLeft ? "\(line) left" : line
        } else if tokensToday > 0 {
            text = "\(tokensToday.formatted(.number.notation(.compactName))) tokens today"
        } else {
            text = "No usage yet"
        }
    }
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
        // Every full window has to reset, and so does the limit that stopped a turn.
        let full = liveWindows(harness, now: now).filter(\.isLimited).map { $0.resetsAt ?? now + Failover.retryInterval }
        let block = blocks[harness].flatMap { $0 > now ? $0 : nil }
        return (full + [block].compactMap(\.self)).max()
    }

    /// The harness stopped a turn on a limit. If it didn't say when that resets, the nearly full
    /// windows of the last reading do.
    func limitReached(_ harness: HarnessKind, resetsAt reset: Date? = nil, now: Date = .now) {
        if let reset, reset > now { return block(harness, until: reset) }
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
