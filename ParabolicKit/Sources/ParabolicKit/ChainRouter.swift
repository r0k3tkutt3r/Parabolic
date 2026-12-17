import Foundation

/// Sends every turn the source finishes on to the target.
public struct Chain: Codable, Hashable, Sendable {
    public static let defaultTemplate = "Output from {source}:\n\n{final_text}"

    public let source: AgentID
    public let target: AgentID
    /// What the target receives, with `{source}` and `{final_text}` filled in.
    public let template: String

    init(source: AgentID, target: AgentID, template: String = Chain.defaultTemplate) {
        self.source = source; self.target = target; self.template = template
    }

    /// People edit chains by hand, and leaving the template out means the default.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(source: try fields.decode(AgentID.self, forKey: .source),
                  target: try fields.decode(AgentID.self, forKey: .target),
                  template: try fields.decodeIfPresent(String.self, forKey: .template) ?? Chain.defaultTemplate)
    }

    func render(source: String, finalText: String) -> String {
        // In one pass, so an output that itself says "{source}" arrives as written.
        template.replacing(/\{(source|final_text)\}/) { $0.output.1 == "source" ? source : finalText }
    }
}

/// A message from another agent, waiting in or on its way to an agent's inbox.
struct AgentMessage: Codable, Hashable, Sendable {
    let text: String
    /// How many chains in a row led to this message; 0 when a person's message did.
    let hops: Int

    init(text: String, hops: Int) { self.text = text; self.hops = hops }

    private enum CodingKeys: CodingKey { case text, hops }

    /// Before chains, an inbox held plain strings.
    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(text: text, hops: 0)
        } else {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(text: try fields.decode(String.self, forKey: .text), hops: try fields.decode(Int.self, forKey: .hops))
        }
    }
}

/// The chains between agents, and where a finished turn goes next.
struct ChainRouter: Equatable, Sendable {
    /// Keeps agents chained in a circle from passing one request around forever.
    static let maxHops = 5

    enum Route: Equatable, Sendable {
        case forward(AgentMessage, to: AgentID)
        case halted(target: AgentID)
    }

    private(set) var chains: [Chain] = []

    init(_ chains: [Chain] = []) { self.chains = chains }

    mutating func connect(_ source: AgentID, to target: AgentID) {
        guard source != target, !chains.contains(where: { $0.source == source && $0.target == target }) else { return }
        chains.append(Chain(source: source, target: target))
    }

    mutating func disconnect(_ source: AgentID, from target: AgentID) {
        chains.removeAll { $0.source == source && $0.target == target }
    }

    mutating func keepAgents(_ exists: (AgentID) -> Bool) {
        chains.removeAll { !exists($0.source) || !exists($0.target) }
    }

    /// Where a turn that `hops` chains led to goes when it finishes. A turn that was stopped, or
    /// that ended without a word, has nothing to send on.
    func routes(for turn: TurnSummary, of source: AgentID, named name: String, hops: Int) -> [Route] {
        guard !turn.interrupted, !turn.finalText.allSatisfy(\.isWhitespace) else { return [] }
        return chains.filter { $0.source == source }.map { chain in
            guard hops < Self.maxHops else { return .halted(target: chain.target) }
            let text = chain.render(source: name, finalText: turn.finalText)
            return .forward(AgentMessage(text: text, hops: hops + 1), to: chain.target)
        }
    }
}
