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

    /// The provider's mark in the asset catalog.
    var logo: String {
        switch self {
        case .claude: "LogoClaude"
        case .codex: "LogoOpenAI"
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

extension AgentDisplayState {
    var colorToken: ColorToken {
        switch self {
        case .ready, .stopped, .finished(isUnseen: false): .textTertiary
        case .working, .waitingForReset: .statusWorking
        case .needs, .readyToContinue: .statusAwaiting
        case .finished(isUnseen: true): .statusFinished
        case .failed: .statusError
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
}

extension ToolCard {
    var symbol: String { call.symbol }
}

extension ToolCall {
    var symbol: String { kind.symbol }
}

extension ToolKind {
    var symbol: String {
        switch self {
        case .read: "doc.text"
        case .write: "doc.badge.plus"
        case .edit: "pencil"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .agent: "person.2"
        case .checklist: "checklist"
        case .compact: "arrow.down.right.and.arrow.up.left"
        case .review: "text.magnifyingglass"
        case .test: "testtube.2"
        case .build: "hammer"
        case .install: "shippingbox"
        case .versionControl: "arrow.triangle.branch"
        case .server: "server.rack"
        case .network: "network"
        case .database: "cylinder.split.1x2"
        case .delete: "trash"
        case .files: "folder"
        case .compose: "square.and.pencil"
        case .send: "paperplane"
        case .spawnAgent: "person.badge.plus"
        case .conversation: "bubble.left.and.bubble.right"
        case .pane: "rectangle.split.2x1"
        case .browser: "safari"
        case .click: "cursorarrow.click"
        case .type: "keyboard"
        case .evaluate: "curlybraces"
        case .screenshot: "camera.viewfinder"
        case .shell: "terminal"
        case .mcp: "puzzlepiece.extension"
        case .generic: "wrench.and.screwdriver"
        }
    }
}

enum Layout {
    static let metadataSpacing: CGFloat = 4
    static let iconSpacing: CGFloat = 8
    static let rowInset: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let turnSpacing: CGFloat = 28
    static let symbolColumn: CGFloat = 20
    static let compactHitTarget: CGFloat = 24
    static let columnWidth: CGFloat = 760
    static let columnPadding: CGFloat = 28

    /// Over the first row of a transcript.
    static let transcriptStart: CGFloat = 24

    /// Under the last row of a transcript.
    static let transcriptEnd: CGFloat = 12

    /// The column's side padding in a pane this wide: a narrow pane gives the room to the text. In whole
    /// points: a row's width is rounded up to the pixel, and what a fraction left over would widen the
    /// transcript, which would change the padding, without end.
    static func columnPadding(for width: CGFloat) -> CGFloat {
        min(columnPadding, max(12, 12 + (width - 360) / (640 - 360) * (columnPadding - 12))).rounded()
    }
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
