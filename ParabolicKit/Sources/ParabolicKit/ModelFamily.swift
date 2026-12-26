import Foundation

/// Models that share a color in the agent tree.
public enum ModelFamily: Hashable, Sendable {
    case opus, sonnet, haiku, fable
    /// One of Codex's, by the word that names it, such as "luna".
    case codex(String)
    /// A model of neither harness that is known here; nil when the model itself isn't known yet.
    case other(String?)

    /// Takes an alias (`opus`) or a full id (`claude-haiku-5-5`).
    public init(model: String?, harness: HarnessKind) {
        let named: [(String, ModelFamily)] = [("opus", .opus), ("sonnet", .sonnet), ("haiku", .haiku), ("fable", .fable)]
        self = named.first { model?.contains($0.0) == true }?.1 ?? .other(model)
    }

    /// Its disc's color on a background, at least 3:1 against it. Placeholder: the same on every one.
    public func fill(on background: RGBA) -> RGBA {
        let hex = switch self {
        case .opus: "#C9784A"
        case .sonnet: "#8E7BE8"
        case .haiku: "#3FA98A"
        case .fable: "#D9678F"
        case .codex, .other: "#5B8FD6"
        }
        return RGBA(hex: hex) ?? background
    }

    /// The model as a label shows it, such as "Haiku 5.5".
    public static func label(for model: String) -> String { model }
}
