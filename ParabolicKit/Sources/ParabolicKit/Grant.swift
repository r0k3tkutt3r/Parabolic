/// What "allow for session" would let an agent do without asking again, as the harness will send it.
public struct Grant: Hashable, Codable, Sendable {
    public enum Scope: Hashable, Codable, Sendable {
        /// Calls of one tool that match a pattern, such as the commands starting with `swift test`.
        case rule(tool: String, pattern: String)
        /// Every call of a tool.
        case tool(String)
        /// A folder added to the ones the agent may work in.
        case folder(String)
        /// Pages of a website, in the agent's own browser.
        case site(String)
        /// Messages to an agent, while it's in the mode with this label.
        case messages(to: String, mode: String)
        /// Network connections to a host.
        case host(String)
        /// The command being asked about, run again in the same folder.
        case sameCommand
        /// Further changes to the files being asked about.
        case sameFiles
    }

    /// Where the grant is kept, which decides what ends it.
    public enum Lifetime: String, Codable, Sendable {
        /// In the agent's own process or harness, so a restart of either forgets it.
        case agentRestart
        /// In the thread on the shared Codex server, which can outlive a restart of the agent.
        case codexSession
        /// In Parabolic, for as long as the agent has this conversation.
        case conversation
    }

    public let scopes: [Scope]
    public let lifetime: Lifetime

    public init(_ scopes: [Scope], lasts lifetime: Lifetime = .agentRestart) {
        self.scopes = scopes; self.lifetime = lifetime
    }

    /// Whether the grant opens up a whole tool or folder rather than the thing asked about.
    public var isBroad: Bool {
        scopes.contains {
            switch $0 {
            case .tool, .folder: true
            case .rule, .site, .messages, .host, .sameCommand, .sameFiles: false
            }
        }
    }

    /// "The command “touch a.txt”, until Parabolic restarts this agent".
    public var words: String {
        let scope = scopes.map(\.words).joined(separator: " and ")
        return scope.prefix(1).uppercased() + scope.dropFirst() + ", " + lifetime.words
    }
}

private extension Grant.Scope {
    var words: String {
        switch self {
        case .rule("Bash", let pattern):
            // The CLI spells "starts with" either way.
            if pattern.hasSuffix(":*") || pattern.hasSuffix(" *") {
                "Bash commands starting with “\(pattern.dropLast(2))”"
            } else {
                pattern.contains("*") ? "Bash commands matching “\(pattern)”" : "the command “\(pattern)”"
            }
        case .rule(let tool, let pattern): "\(tool) calls matching “\(pattern)”"
        case .tool(let tool): "every use of \(tool)"
        case .folder(let path): "access to the folder “\(path)”"
        case .site(let site): "its browser on \(site)"
        case .messages(let name, let mode): "messages to \(name) while it’s in “\(mode)”"
        case .host(let host): "network connections to \(host)"
        case .sameCommand: "this same command in this folder"
        case .sameFiles: "later changes to these same files"
        }
    }
}

private extension Grant.Lifetime {
    var words: String {
        switch self {
        case .agentRestart: "until Parabolic restarts this agent"
        case .codexSession: "until this agent's Codex session ends"
        case .conversation: "until you clear this conversation or quit Parabolic"
        }
    }
}
