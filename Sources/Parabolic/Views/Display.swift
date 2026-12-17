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

extension AgentStatus {
    var label: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .awaitingApproval: "Awaiting approval"
        case .finished: "Finished"
        case .error: "Error"
        }
    }

    var colorToken: ColorToken {
        switch self {
        case .idle: .statusIdle
        case .working: .statusWorking
        case .awaitingApproval: .statusAwaiting
        case .finished: .statusFinished
        case .error: .statusError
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
