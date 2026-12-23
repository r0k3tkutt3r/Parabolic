import Foundation

/// What a command needs from the composer it was typed in.
public enum ComposerRequest: Equatable, Sendable {
    case pickModel
    case openConnections(ConnectionsTab)
    /// Nothing was sent, so what's typed stays.
    case keepDraft
}

extension AppCommand {
    /// What the composer does itself for this command, with or without an agent.
    public var composerRequest: ComposerRequest? {
        switch self {
        case .model: .pickModel
        case .mcp: .openConnections(.servers)
        case .plugin: .openConnections(.plugins)
        case .clear, .status, .usage, .resume, .help: nil
        }
    }
}

extension AgentSession {
    /// Takes what the user typed: runs it if it's a command, else sends it as a message.
    /// `set` is the harness whose command names the user types.
    public func submit(_ text: String, attachments: [Attachment] = [], commands: SlashTable, set: HarnessKind) -> ComposerRequest? {
        let submission = commands.submission(text, hasAttachments: !attachments.isEmpty, set: set, target: record.harness)
        guard let match = submission.command else {
            send(text, attachments: attachments)
            return nil
        }
        switch match.action {
        case .app(let command):
            return run(command, match, typed: text, commands: commands, set: set)
        case .unsupported(let advice):
            let refusal = "\(match.name) isn't available for \(record.harness.displayName) agents."
            answer(text, advice.isEmpty ? refusal : "\(refusal) \(advice)")
        case .passthrough(let command):
            startCommand(match, typed: text) {
                try await $0.send(UserInput(text: match.arguments.isEmpty ? command : "\(command) \(match.arguments)"))
            }
        case .prompt(let instructions):
            startCommand(match, typed: text) {
                try await $0.send(UserInput(text: match.arguments.isEmpty ? instructions : "\(instructions)\n\n\(match.arguments)"))
            }
        case .rpc(let method):
            guard match.arguments.isEmpty || method.takesInstructions else {
                answer(text, "\(match.name) takes no instructions for \(record.harness.displayName) agents. Type it on its own.")
                return nil
            }
            // Codex steers neither a compaction nor a review.
            startCommand(match, typed: text, canSteer: false) { try await $0.perform(method.action(match.arguments)) }
        }
        return nil
    }

    /// Commands can't steer: Codex drops the running turn to compact, and Claude runs them after it.
    private func startCommand(_ match: SlashTable.Match, typed: String, canSteer: Bool = true,
                              _ call: @escaping @Sendable (any Harness) async throws -> Void) {
        guard !status.isMidTurn else {
            answer(typed, "\(match.name) has to wait for this turn to end. Stop it, or try again when it's done.")
            return
        }
        startTurn(showing: typed, canSteer: canSteer, call)
    }

    private func run(_ command: AppCommand, _ match: SlashTable.Match, typed: String,
                     commands: SlashTable, set: HarnessKind) -> ComposerRequest? {
        switch command {
        case .mcp, .plugin:
            return command.composerRequest
        case .clear:
            clear()
            // Text after the command opens the new conversation.
            if !match.arguments.isEmpty { send(match.arguments) }
        case .status:
            answer(typed, statusReport)
        case .usage:
            answer(typed, usageReport)
        case .resume:
            guard !status.isMidTurn else {
                answer(typed, "\(match.name) has to wait for this turn to end. Stop it, or try again when it's done.")
                return nil
            }
            conversationSearch = match.arguments
        case .help:
            let lines = commands.suggestions(for: "/", set: set).map { "\($0.name)  \($0.summary)" }
            answer(typed, lines.joined(separator: "\n"))
        case .model:
            guard !status.isMidTurn else {
                answer(typed, "The model can change once this turn ends.")
                return nil
            }
            guard !match.arguments.isEmpty else { return .pickModel }
            let option = ModelCatalog.shared.options(for: record.harness).first {
                [$0.id, $0.displayName].contains { $0.caseInsensitiveCompare(match.arguments) == .orderedSame }
            }
            guard let option else { return .pickModel }
            choose(option)
            answer(typed, "Now on \(option.displayName).")
        }
        return nil
    }

    /// Switches model. A model that can't run at the old effort or speed falls back to its own.
    public func choose(_ option: ModelOption) {
        reconfigure { record in
            record.model = option.id
            if let effort = record.effort, !option.efforts.contains(effort) { record.effort = nil }
            if !option.supportsFastMode { record.fastMode = nil }
        }
    }

    private var statusReport: String {
        ([
            "\(record.harness.displayName) on \(record.model)" + (record.effort.map { ", \($0) effort" } ?? ""),
            "Permissions: \(record.harness.label(for: permissionMode))",
            "Session: \(record.sessionID ?? "not started")",
        ] + spending).joined(separator: "\n")
    }

    /// What the agent has used, then how much of the account's limits is gone.
    private var usageReport: String {
        let now = Date.now
        let limits = (limits(record.harness)?.windows ?? []).map { window in
            "\(window.title) limit: " + [window.usageText(at: now, as: limitDisplay()), window.resetText(at: now)].compactMap(\.self).joined(separator: ", ")
        }
        return ((spending.isEmpty ? ["This agent hasn't used any tokens yet."] : spending)
                + (limits.isEmpty ? ["\(record.harness.displayName) hasn't reported this account's limits yet."] : limits))
            .joined(separator: "\n")
    }

    private var spending: [String] {
        let turns = transcript.items.compactMap { if case .turnEnd(_, let summary) = $0 { summary } else { nil } }
        var lines: [String] = []
        if !turns.isEmpty {
            let input = turns.compactMap(\.inputTokens).reduce(0, +), output = turns.compactMap(\.outputTokens).reduce(0, +)
            lines.append("Tokens: \(input.formatted()) in, \(output.formatted()) out over \(turns.count) turn\(turns.count == 1 ? "" : "s")")
        }
        let costs = turns.compactMap(\.costUSD)
        if !costs.isEmpty {
            lines.append("Cost: " + costs.reduce(0, +).formatted(.currency(code: "USD").precision(.fractionLength(2...4))))
        }
        return lines
    }
}
