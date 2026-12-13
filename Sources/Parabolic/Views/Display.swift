import SwiftUI
import ParabolicKit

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

    /// A turn is in flight, so a message steers it and the composer offers Stop.
    var isMidTurn: Bool { self == .working || self == .awaitingApproval }

    var color: Color {
        switch self {
        case .idle: .secondary.opacity(0.6)
        case .working: .blue
        case .awaitingApproval: .orange
        case .finished: .green
        case .error: .red
        }
    }
}

extension ToolCall {
    var symbol: String {
        switch name.lowercased() {
        case "bash", "shell", "command_execution": "terminal"
        case "read": "doc.text"
        case "write": "doc.badge.plus"
        case "edit", "multiedit", "notebookedit": "pencil"
        case "grep", "glob", "ls": "magnifyingglass"
        case "webfetch", "websearch": "globe"
        case "task", "agent": "person.2"
        case "todowrite": "checklist"
        default: "wrench.and.screwdriver"
        }
    }
}

enum Layout {
    static let columnWidth: CGFloat = 760
    static let columnPadding: CGFloat = 24
}
