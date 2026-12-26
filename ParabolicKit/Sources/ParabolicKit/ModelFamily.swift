import Foundation

/// Models that share a color in the agent tree.
public enum ModelFamily: Hashable, Sendable {
    case opus, sonnet, haiku, fable
    /// One of Codex's, by the word that names it, such as "luna".
    case codex(String)
    /// A model of neither harness that is known here; nil when the model itself isn't known yet.
    case other(String?)

    private static let claude: [String: ModelFamily] = ["opus": .opus, "sonnet": .sonnet, "haiku": .haiku, "fable": .fable]
    private static let codexWords: Set<String> = ["sol", "astra", "luna", "terra"]

    private static func words(_ model: String) -> [String] {
        model.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Takes an alias (`opus`) or a full id (`claude-haiku-5-5`).
    public init(model: String?, harness: HarnessKind) {
        guard let model else { self = .other(nil); return }
        let words = Self.words(model)
        if let family = words.lazy.compactMap({ Self.claude[$0] }).first {
            self = family
        // A bare "sol" is Codex's only on Codex. A full id says so itself, even after its agent has moved to Claude.
        } else if harness == .codex || words.contains("gpt"), let word = words.first(where: Self.codexWords.contains) {
            self = .codex(word)
        } else {
            self = .other(model)
        }
    }

    /// Its disc's color on a background, at least 3:1 against it.
    public func fill(on background: RGBA) -> RGBA {
        // Where white stands out from the background more than black does.
        let onDark = background.luminance < 0.179
        let color = RGBA(hex: onDark ? tones.dark : tones.light)!
        guard RGBA.contrast(color, on: background) < 3 else { return color }
        // Mixing toward white or black keeps the hue, so go only as far as this background needs.
        let end = RGBA(hex: onDark ? "#FFFFFF" : "#000000")!
        var short = 0.0, enough = 1.0
        for _ in 0..<12 {
            let middle = (short + enough) / 2
            if RGBA.contrast(color.mixed(with: end, amount: middle), on: background) < 3 { short = middle } else { enough = middle }
        }
        return color.mixed(with: end, amount: enough)
    }

    /// For dark and light backgrounds; lightness varies as much as hue, to keep families apart for color-blind eyes.
    private var tones: (dark: String, light: String) {
        switch self {
        case .opus: ("#C56B23", "#CC712A")
        case .sonnet: ("#DBB2FF", "#AA6FF1")
        case .haiku: ("#73F3B9", "#04A06D")
        case .fable: ("#FF909F", "#A33B4F")
        case .codex("sol"): ("#029CD8", "#015684")
        case .codex("astra"): ("#6973FB", "#3022A8")
        case .codex("luna"): ("#CFE8FF", "#7D8BB5")
        case .codex("terra"): ("#22C8C5", "#017F8C")
        case .codex(let name), .other(let name?): Self.spare(for: name)
        case .other(nil): ("#868686", "#3D3D3D")
        }
    }

    /// Olive, leaf or orchid, which no known family uses.
    private static func spare(for name: String) -> (dark: String, light: String) {
        let spares = [("#BEAC3D", "#857505"), ("#84BF4B", "#48801F"), ("#E773D1", "#A62E93")]
        // FNV-1a, because `Hasher` is seeded anew at every launch.
        let hash = name.lowercased().utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return spares[Int(hash % UInt64(spares.count))]
    }

    /// The model as a label shows it, such as "Haiku 5.5".
    public static func label(for model: String) -> String {
        let words = words(model)
        if let at = words.firstIndex(where: { claude[$0] != nil }), at == 0 || words.contains("claude") {
            // A version number is one or two digits, which a date isn't. Older ids put it before the name.
            func isVersion(_ word: String) -> Bool { word.count <= 2 && word.allSatisfy(\.isNumber) }
            var version = Array(words[(at + 1)...].prefix(while: isVersion))
            if version.isEmpty { version = words[..<at].reversed().prefix(while: isVersion).reversed() }
            let name = words[at].capitalized
            return version.isEmpty ? name : "\(name) \(version.joined(separator: "."))"
        }
        let parts = model.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if (2...3).contains(parts.count), parts[0] == "gpt", parts[1].first?.isNumber == true,
           parts[1].allSatisfy({ $0.isNumber || $0 == "." }), parts.count == 2 || codexWords.contains(parts[2]) {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        return model
    }
}
