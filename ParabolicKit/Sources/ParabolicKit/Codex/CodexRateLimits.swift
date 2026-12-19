import Foundation

/// The account's limits as the app-server reports them: a full read, then sparse updates to merge in.
struct CodexRateLimits {
    /// One metered limit, which has up to two windows.
    struct Bucket: Decodable {
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
        let limitId: String?
        let limitName: String?
        let primary: Window?
        let secondary: Window?
    }

    struct ReadResult: Decodable {
        /// The main limit alone, from servers that don't send the rest.
        let rateLimits: Bucket
        let rateLimitsByLimitId: [String: Bucket]?
    }

    struct Update: Decodable { let rateLimits: Bucket }

    private static let mainLimit = "codex"
    private var buckets: [String: Bucket] = [:]

    init() {}

    init(_ read: ReadResult) {
        buckets = read.rateLimitsByLimitId ?? [read.rateLimits.limitId ?? Self.mainLimit: read.rateLimits]
    }

    /// A field missing from an update is unknown, not cleared.
    mutating func merge(_ update: Update) {
        let new = update.rateLimits
        let id = new.limitId ?? Self.mainLimit
        let old = buckets[id]
        buckets[id] = Bucket(limitId: id, limitName: new.limitName ?? old?.limitName,
                             primary: new.primary ?? old?.primary, secondary: new.secondary ?? old?.secondary)
    }

    /// Every window, the main limit's first. Other limits cover one model each, so theirs carry its name.
    var windows: [RateLimitWindow] {
        let others = buckets.keys.filter { $0 != Self.mainLimit }.sorted()
        return ([Self.mainLimit] + others).flatMap { id -> [RateLimitWindow] in
            guard let bucket = buckets[id] else { return [] }
            return [("primary", bucket.primary), ("secondary", bucket.secondary)].compactMap { slot, window in
                window.map {
                    let span = $0.windowDurationMins.map(Self.title(minutes:)) ?? "Limit"
                    return RateLimitWindow(name: "\(id)/\(slot)",
                                           title: id == Self.mainLimit ? span : "\(span) \(bucket.limitName ?? id)",
                                           utilization: $0.usedPercent / 100,
                                           resetsAt: $0.resetsAt.map(Date.init(timeIntervalSince1970:)),
                                           isLimited: $0.usedPercent >= 100,
                                           coversOneModel: id == Self.mainLimit ? nil : true)
                }
            }
        }
    }

    private static func title(minutes: Int) -> String {
        let day = 24 * 60
        return switch minutes {
        case 7 * day: "Weekly"
        case 28 * day...31 * day: "Monthly"
        case day...: "\(minutes / day)-day"
        case 60...: "\(minutes / 60)-hour"
        default: "\(minutes)-minute"
        }
    }
}
