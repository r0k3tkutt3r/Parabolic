import Foundation

/// Sends turns the source finishes on to the target: every one, or for a start, only the next.
public struct Chain: Codable, Hashable, Sendable {
    public static let defaultTemplate = "Output from {source}:\n\n{final_text}"

    public let source: AgentID
    public let target: AgentID
    /// What the target receives, with `{source}` and `{final_text}` filled in.
    public let template: String
    /// false for a start, which goes away once it runs.
    public let repeats: Bool

    private static let finalMessagePart = "\n\n" + defaultTemplate

    init(source: AgentID, target: AgentID, template: String = Chain.defaultTemplate, repeats: Bool = true) {
        self.source = source; self.target = target; self.template = template; self.repeats = repeats
    }

    /// A start.
    init(source: AgentID, target: AgentID, prompt: String, includesFinalMessage: Bool) {
        self.init(source: source, target: target, template: prompt + (includesFinalMessage ? Self.finalMessagePart : ""), repeats: false)
    }

    /// Whether the source's final message follows the prompt the user wrote.
    public var includesFinalMessage: Bool { template.hasSuffix(Self.finalMessagePart) }
    /// What the user wrote for a start.
    public var prompt: String {
        includesFinalMessage ? String(template.dropLast(Self.finalMessagePart.count)) : template
    }
    var usesFinalText: Bool { template.contains("{final_text}") }

    /// People edit chains by hand, and leaving the template out means the default. Chains saved
    /// before starts existed all repeat.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(source: try fields.decode(AgentID.self, forKey: .source),
                  target: try fields.decode(AgentID.self, forKey: .target),
                  template: try fields.decodeIfPresent(String.self, forKey: .template) ?? Chain.defaultTemplate,
                  repeats: try fields.decodeIfPresent(Bool.self, forKey: .repeats) ?? true)
    }

    /// Without a final text, only the prompt is left to send.
    func render(source: String, finalText: String?) -> String {
        // In one pass, so an output that itself says "{source}" arrives as written.
        (finalText == nil ? prompt : template)
            .replacing(/\{(source|final_text)\}/) { $0.output.1 == "source" ? source : finalText ?? "" }
    }
}

/// A message from another agent, waiting in or on its way to an agent's inbox.
struct AgentMessage: Codable, Hashable, Sendable {
    let text: String
    /// How many times in a row agents have passed work on, counting this one, since a person's message.
    let hops: Int
    /// nil when no loop can come of it, as with a start, and in an inbox saved before senders were kept.
    let sender: AgentID?

    init(text: String, hops: Int, sender: AgentID? = nil) { self.text = text; self.hops = hops; self.sender = sender }

    private enum CodingKeys: CodingKey { case text, hops, sender }

    /// Before chains, an inbox held plain strings.
    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(text: text, hops: 0)
        } else {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(text: try fields.decode(String.self, forKey: .text), hops: try fields.decode(Int.self, forKey: .hops),
                      sender: try fields.decodeIfPresent(AgentID.self, forKey: .sender))
        }
    }
}

/// Agents whose work comes back around to them.
public struct ChainLoop: Hashable, Sendable {
    public let agents: Set<AgentID>
    /// How many times in a row they have passed work on since a person's last message.
    public let passes: Int
}

/// The chains between agents, and where a finished turn goes next.
struct ChainRouter: Equatable, Sendable {
    struct Route: Equatable, Sendable {
        let message: AgentMessage
        let chain: Chain
    }

    private(set) var chains: [Chain] = []

    init(_ chains: [Chain] = []) { self.chains = chains }

    mutating func connect(_ source: AgentID, to target: AgentID) {
        if chain(from: source, to: target)?.repeats != true { connect(Chain(source: source, target: target)) }
    }

    /// Takes the place of any chain the two have.
    mutating func connect(_ chain: Chain) {
        guard chain.source != chain.target else { return }
        if let index = chains.firstIndex(where: { $0.source == chain.source && $0.target == chain.target }) {
            chains[index] = chain
        } else {
            chains.append(chain)
        }
    }

    func chain(from source: AgentID, to target: AgentID) -> Chain? {
        chains.first { $0.source == source && $0.target == target }
    }

    mutating func disconnect(_ source: AgentID, from target: AgentID) {
        chains.removeAll { $0.source == source && $0.target == target }
    }

    mutating func keepAgents(_ exists: (AgentID) -> Bool) {
        chains.removeAll { !exists($0.source) || !exists($0.target) }
    }

    /// The agents on a circle that runs through `chain`, or none. `messages` are links between agents
    /// that write to each other without a chain. A start runs once, so it closes no circle.
    func circle(through chain: Chain, messages: [(from: AgentID, to: AgentID)]) -> Set<AgentID> {
        guard chain.repeats else { return [] }
        let links = chains.filter(\.repeats).map { (from: $0.source, to: $0.target) } + messages
        func reached(from start: AgentID, along links: [(from: AgentID, to: AgentID)]) -> Set<AgentID> {
            var found: Set = [start], next = [start]
            while let agent = next.popLast() {
                next += links.compactMap { $0.from == agent && found.insert($0.to).inserted ? $0.to : nil }
            }
            return found
        }
        let after = reached(from: chain.target, along: links)
        guard after.contains(chain.source) else { return [] }
        return after.intersection(reached(from: chain.source, along: links.map { (from: $0.to, to: $0.from) }))
    }

    /// Where a turn that came of `hops` passes goes when it finishes. A turn that was stopped sets off
    /// nothing, and one that ended without a word only the starts that don't pass its words on.
    func routes(for turn: TurnSummary, of source: AgentID, named name: String, hops: Int) -> [Route] {
        guard !turn.interrupted else { return [] }
        let isWordless = turn.finalText.allSatisfy(\.isWhitespace)
        return chains.filter { $0.source == source && !(isWordless && ($0.repeats || $0.usesFinalText)) }.map { chain in
            let text = chain.render(source: name, finalText: turn.finalText)
            return Route(message: AgentMessage(text: text, hops: hops + 1, sender: chain.repeats ? source : nil), chain: chain)
        }
    }
}
