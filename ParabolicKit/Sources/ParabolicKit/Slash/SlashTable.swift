import Foundation

/// What a slash command does on one harness. In JSON, an object with one key naming the kind:
/// `{ "passthrough": "/compact" }`.
public enum SlashAction: Hashable, Sendable {
    /// Sends the harness its own command as a user message.
    case passthrough(String)
    /// Calls a harness method.
    case rpc(HarnessMethod)
    /// Parabolic does it.
    case app(AppCommand)
    /// Sends these instructions as a user message.
    case prompt(String)
    /// The harness has no such thing; the text, if any, says what to do instead.
    case unsupported(String)
}

/// The harness methods a command can call, by the name the Codex app-server gives them.
public enum HarnessMethod: String, Codable, Sendable {
    case compact = "thread/compact/start"
    case review = "review/start"

    var takesInstructions: Bool { self == .review }

    func action(_ instructions: String) -> HarnessAction {
        switch self {
        case .compact: .compact()
        case .review: .review(instructions: instructions.isEmpty ? nil : instructions)
        }
    }
}

public enum AppCommand: String, Codable, Sendable {
    case clear, model, status, usage, resume, help, mcp, plugin
}

extension SlashAction: Decodable {
    private enum Kind: String, CodingKey, CaseIterable { case passthrough, rpc, app, prompt, unsupported }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Kind.self)
        guard let kind = c.allKeys.first, c.allKeys.count == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription:
                "An action has exactly one of: \(Kind.allCases.map(\.rawValue).joined(separator: ", "))"))
        }
        switch kind {
        case .passthrough: self = .passthrough(try c.decode(String.self, forKey: kind))
        case .rpc: self = .rpc(try c.decode(HarnessMethod.self, forKey: kind))
        case .app: self = .app(try c.decode(AppCommand.self, forKey: kind))
        case .prompt: self = .prompt(try c.decode(String.self, forKey: kind))
        case .unsupported: self = .unsupported(try c.decode(String.self, forKey: kind))
        }
    }
}

/// One command, whatever each harness calls it.
public struct SlashCommand: Hashable, Sendable, Identifiable {
    public let id: String
    public internal(set) var summary: String
    /// What each harness's users type, with the slash, the listed name first.
    public internal(set) var names: [HarnessKind: [String]]
    public internal(set) var actions: [HarnessKind: SlashAction]
}

/// A command as the composer offers it.
public struct SlashSuggestion: Hashable, Sendable, Identifiable {
    public let name: String
    public let summary: String
    public var id: String { name }
}

/// Every slash command Parabolic translates, read from `slash-commands.json`.
public struct SlashTable: Hashable, Sendable {
    public private(set) var commands: [SlashCommand]

    /// What typed text asks for on one harness.
    public struct Match: Hashable, Sendable {
        public let id: String
        /// The command as typed, without its arguments.
        public let name: String
        public let arguments: String
        public let action: SlashAction
    }

    public enum Submission: Equatable, Sendable {
        case message
        case messageWithCommand
        case command(Match)

        public var command: Match? {
            if case .command(let match) = self { return match }
            return nil
        }
    }

    /// A command can only run without attachments.
    public func submission(_ text: String, hasAttachments: Bool, set: HarnessKind, target: HarnessKind) -> Submission {
        guard let match = match(text, set: set, target: target) else { return .message }
        return hasAttachments ? .messageWithCommand : .command(match)
    }

    public static let bundled: SlashTable = {
        let url = Bundle.module.url(forResource: "slash-commands", withExtension: "json")!
        // Ours, and covered by tests: a mistake in it is a build that must not ship.
        return try! SlashTable(commands: []).merging(Data(contentsOf: url))
    }()

    /// This table with a JSON list of commands laid over it. A listed command replaces only the
    /// fields, names and actions it gives; one with a new id is added.
    public func merging(_ json: Data) throws -> SlashTable {
        var merged = self
        for entry in try JSONDecoder().decode([Entry].self, from: json) {
            let index = merged.commands.firstIndex { $0.id == entry.id } ?? merged.commands.endIndex
            if index == merged.commands.endIndex {
                merged.commands.append(SlashCommand(id: entry.id, summary: "", names: [:], actions: [:]))
            }
            if let summary = entry.summary { merged.commands[index].summary = summary }
            merged.commands[index].names.merge(entry.aliases?.mapValues(\.list) ?? [:]) { $1 }
            merged.commands[index].actions.merge(entry.actions ?? [:]) { $1 }
        }
        return merged
    }

    /// The command `text` runs on `target`, read in the names of the `set` the user picked, or else
    /// the target's own. nil for anything else, which is an ordinary message: the harness may know
    /// the command itself, as Claude does a skill.
    public func match(_ text: String, set: HarnessKind, target: HarnessKind) -> Match? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        let name = String(text.prefix { !$0.isWhitespace })
        guard let command = command(named: name, in: set) ?? command(named: name, in: target) else { return nil }
        return Match(id: command.id, name: name,
                     arguments: text.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines),
                     action: command.actions[target] ?? .unsupported(""))
    }

    /// The commands that complete a half-typed name, under the names of `set`.
    public func suggestions(for text: String, set: HarnessKind) -> [SlashSuggestion] {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
        let typed = text.lowercased()
        return commands.compactMap { command in
            command.names[set]?.first { $0.lowercased().hasPrefix(typed) }
                .map { SlashSuggestion(name: $0, summary: command.summary) }
        }
    }

    private func command(named name: String, in set: HarnessKind) -> SlashCommand? {
        commands.first { $0.names[set]?.contains { $0.caseInsensitiveCompare(name) == .orderedSame } == true }
    }

    private struct Entry: Decodable {
        let id: String
        let summary: String?
        let aliases: [HarnessKind: Names]?
        let actions: [HarnessKind: SlashAction]?
    }

    /// One name, or several.
    private struct Names: Decodable {
        let list: [String]

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            list = try (try? c.decode(String.self)).map { [$0] } ?? c.decode([String].self)
        }
    }
}
