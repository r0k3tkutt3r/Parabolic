import SwiftUI
import ParabolicKit
import ThinkingOrbs

/// Display-only strings, icons and colors. Views never branch on harness kind for behavior.
extension HarnessKind {
    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    var symbol: String {
        switch self {
        case .claude: "sparkles"
        case .codex: "chevron.left.forwardslash.chevron.right"
        }
    }
}

extension HarnessKind {
    /// Words this harness's own spinner cycles through while it works, shown in place of "Thinking",
    /// "Reading" and the like when the user asks for them. Empty for a harness with none.
    var activityVerbs: [String] {
        switch self {
        case .claude: Self.claudeVerbs
        case .codex: []
        }
    }

    private static let claudeVerbs = """
        Osmosing
        Marinating
        Transfiguring
        Mulling
        Roosting
        Determining
        Scampering
        Contemplating
        Tinkering
        Calculating
        Envisioning
        Caramelizing
        Crunching
        Herding
        Actualizing
        Newspapering
        Undulating
        Whatchamacalliting
        Spelunking
        Metamorphosing
        Booping
        Beboppin'
        Gesticulating
        Polishing
        Precipitating
        Kerfuffling
        Burrowing
        Nucleating
        Brewing
        Transmogrifying
        Prestidigitating
        Wandering
        Accomplishing
        Vibing
        Enchanting
        Boondoggling
        Whisking
        Gallivanting
        Hyperspacing
        Hatching
        Photosynthesizing
        Clauding
        Cerebrating
        Boogieing
        Pondering
        Considering
        Topsy-turvying
        Swooping
        Fermenting
        Zesting
        Incubating
        Cultivating
        Meandering
        Perambulating
        Philosophizing
        Cascading
        Concocting
        Hullaballooing
        Deciphering
        Dilly-dallying
        Perusing
        Slithering
        Pouncing
        Galloping
        Symbioting
        Ebbing
        Garnishing
        Shimmying
        Fiddle-faddling
        Reticulating
        Honking
        Frosting
        Tempering
        Inferring
        Sprouting
        Smooshing
        Doodling
        Whirring
        Synthesizing
        Drizzling
        Ideating
        Noodling
        Thundering
        Cooking
        Discombobulating
        Effecting
        Bloviating
        Puzzling
        Waddling
        Sock-hopping
        Quantumizing
        Proofing
        Seasoning
        Composing
        Catapulting
        Wrangling
        Leavening
        Baking
        Architecting
        Mustering
        Befuddling
        Stewing
        Churning
        Embellishing
        Ruminating
        Gitifying
        Puttering
        Scurrying
        Orbiting
        Whirlpooling
        Transmuting
        Lollygagging
        Fluttering
        Frolicking
        Infusing
        Shenaniganing
        Razzmatazzing
        Nebulizing
        Spinning
        Flibbertigibbeting
        Blanching
        Schlepping
        Misting
        Bunning
        Sketching
        Manifesting
        Beaming
        Imagining
        Sublimating
        Julienning
        Onioning
        Jitterbugging
        Pollinating
        Crafting
        Twisting
        Levitating
        Unfurling
        Harmonizing
        Improvising
        Tomfoolering
        Crystallizing
        Pontificating
        Wibbling
        Bootstrapping
        Cogitating
        Grooving
        Orchestrating
        Percolating
        Gusting
        Ionizing
        Actioning
        Kneading
        Flummoxing
        Unraveling
        Razzle-dazzling
        Zigzagging
        Recombobulating
        Germinating
        Swirling
        Channeling
        Forging
        Combobulating
        Skedaddling
        Warping
        Finagling
        Elucidating
        Billowing
        Deliberating
        Simmering
        Moseying
        Moonwalking
        Choreographing
        Flambéing
        Sautéing
        """.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
}

extension AgentStatus {
    var label: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .awaitingApproval: "Awaiting approval"
        case .finished: "Finished"
        case .error: "Error"
        case .waitingForReset: "Waiting for reset"
        }
    }

    var colorToken: ColorToken {
        switch self {
        case .idle: .statusIdle
        case .working: .statusWorking
        case .awaitingApproval: .statusAwaiting
        case .finished: .statusFinished
        case .error: .statusError
        case .waitingForReset: .statusWorking
        }
    }
}

extension AgentActivity {
    var orb: OrbDesign {
        switch self {
        case .thinking: .breathing
        case .reasoning: .solving
        case .writing: .composing
        case .awaitingApproval: .listening
        case .tool(.reading), .tool(.searching), .tool(.browsing): .searching
        case .tool(.editing): .shaping
        case .tool(.running): .working
        case .tool(.delegating), .tool(.planning): .weaving
        case .tool(.compacting): .breathing
        case .tool(.other): .connecting
        }
    }

    /// The words for this activity: the turn's verb when there is one, except that waiting on the user stays plain.
    func label(verb: String?) -> String {
        guard let verb, self != .awaitingApproval else { return label }
        return verb
    }

    var label: String {
        switch self {
        case .thinking: "Thinking"
        case .reasoning: "Reasoning"
        case .writing: "Writing"
        case .awaitingApproval: "Waiting for you"
        case .tool(.reading): "Reading"
        case .tool(.searching): "Searching"
        case .tool(.browsing): "Searching the web"
        case .tool(.editing): "Editing"
        case .tool(.running): "Running a command"
        case .tool(.delegating): "Running a subagent"
        case .tool(.planning): "Planning"
        case .tool(.compacting): "Compacting"
        case .tool(.other): "Calling a tool"
        }
    }
}

extension ToolCard {
    /// Filtered, a read looks like one whichever tool made it, matching its title.
    func symbol(raw: Bool) -> String { !raw && activity == .reading ? "doc.text" : call.symbol }
}

extension ToolCall {
    var symbol: String {
        switch name.lowercased() {
        case let name where name.hasPrefix("mcp__parabolic__"): "bubble.left.and.bubble.right"
        case "bash", "shell", "command_execution": "terminal"
        case "read": "doc.text"
        case "write": "doc.badge.plus"
        case "edit", "multiedit", "notebookedit": "pencil"
        case "grep", "glob", "ls": "magnifyingglass"
        case "webfetch", "websearch": "globe"
        case "task", "agent": "person.2"
        case "todowrite", "taskcreate", "taskupdate", "tasklist", "taskget", "goal": "checklist"
        case "compact": "arrow.down.right.and.arrow.up.left"
        case "review": "text.magnifyingglass"
        default: "wrench.and.screwdriver"
        }
    }
}

enum Layout {
    static let columnWidth: CGFloat = 760
    static let columnPadding: CGFloat = 28
    static let cardRadius: CGFloat = 10
}

extension HarnessKind {
    /// The harness after this one, wrapping: what a click on a new chat's harness chip picks.
    var next: HarnessKind {
        let all = HarnessKind.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

extension FailoverPolicy {
    var label: String {
        switch self {
        case .off: "Off"
        case .once: "Switch"
        case .pingPong: "Ping-pong"
        }
    }

    var summary: String {
        switch self {
        case .off: "An agent that hits its usage limit stops there."
        case .once: "The task moves to the other harness once, on that harness's default model. After that it waits for its own limit to reset."
        case .pingPong: "The task moves to the other harness each time one runs out, on that harness's default model. With both out, it waits for the earlier reset."
        }
    }
}
