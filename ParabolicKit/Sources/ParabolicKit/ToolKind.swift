/// What a tool does for its transcript icon. Output folding uses ToolActivity.
public enum ToolKind: Hashable, Sendable {
    case read, write, edit, search, web, agent, checklist, compact, review
    case test, build, install, versionControl, server, network, database, delete, files
    case compose, send, spawnAgent, conversation, pane, browser, click, type, evaluate, screenshot
    case shell, mcp, generic

    fileprivate static func classify(name: String, command: @autoclosure () -> String?) -> Self {
        switch name {
        case "read", "notebookread", "view image": return .read
        case "write": return .write
        case "edit", "multiedit", "notebookedit": return .edit
        case "grep", "glob", "ls", "toolsearch": return .search
        case "webfetch", "websearch": return .web
        case "task", "agent": return .agent
        case "todowrite", "taskcreate", "taskupdate", "tasklist", "taskget", "goal", "exitplanmode": return .checklist
        case "compact": return .compact
        case "review": return .review
        default: break
        }

        if let bridge = BridgeTool(qualifiedName: name) {
            switch bridge {
            case .listAgents, .readTranscript: return .conversation
            case .sendMessage: return .send
            case .openPane: return .pane
            case .spawnAgent: return .spawnAgent
            case .renameSession: return .edit
            case .readyToCompact: return .compact
            case .browserNavigate, .browserRead, .browserSnapshot: return .browser
            case .browserClick: return .click
            case .browserType: return .type
            case .browserEval: return .evaluate
            case .browserScreenshot: return .screenshot
            }
        }

        switch name {
        case "bash", "shell", "command_execution":
            return command().flatMap(shellKind) ?? .shell
        case "bashoutput":
            return .shell
        default:
            guard name.hasPrefix("mcp__") else { return .generic }
            let qualified = name.dropFirst(5)
            guard let separator = qualified.firstRange(of: "__") else { return .mcp }
            let tool = qualified[separator.upperBound...]
            if tool.contains("screenshot") { return .screenshot }
            switch tool.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." }).first {
            case "search", "find", "query": return .search
            case "get", "list", "read", "fetch": return .read
            case "create", "add", "write", "update", "edit": return .compose
            case "delete", "remove": return .delete
            case "send", "reply": return .send
            default: return .mcp
            }
        }
    }

    private static func shellKind(_ command: String) -> Self? {
        guard let parts = ShellWords.parse(command) else { return nil }
        for part in parts {
            let words = part.drop(while: {
                ["sudo", "env", "time", "nohup"].contains($0) || $0.prefixMatch(of: /^[a-zA-Z_][a-zA-Z_0-9]*=/) != nil
            })
            guard let path = words.first else { continue }
            let program = path.split(separator: "/").last
            let arguments = words.dropFirst()
            let first = arguments.first
            let second = arguments.dropFirst().first

            switch (program, first, second) {
            case ("bash"?, "-lc"?, let script?), ("zsh"?, "-lc"?, let script?),
                 ("bash"?, "-c"?, let script?), ("zsh"?, "-c"?, let script?),
                 ("sh"?, "-lc"?, let script?), ("sh"?, "-c"?, let script?):
                if let kind = shellKind(script) { return kind }
            case ("swift"?, "test"?, _), ("npm"?, "test"?, _), ("cargo"?, "test"?, _),
                 ("go"?, "test"?, _), ("make"?, "test"?, _), ("pytest"?, _, _), ("jest"?, _, _), ("vitest"?, _, _):
                return .test
            case ("swift"?, "build"?, _), ("cargo"?, "build"?, _), ("npm"?, "run"?, "build"?),
                 ("xcodebuild"?, _, _), ("make"?, _, _), ("tsc"?, _, _):
                return .build
            case ("npm"?, "install"?, _), ("pnpm"?, "add"?, _), ("pip"?, "install"?, _), ("pip3"?, "install"?, _),
                 ("brew"?, "install"?, _), ("cargo"?, "add"?, _):
                return .install
            case ("git"?, _, _), ("gh"?, _, _), ("but"?, _, _): return .versionControl
            case ("npm"?, "run"?, "dev"?), ("vite"?, _, _), ("python"?, "-m"?, "http.server"?),
                 ("python3"?, "-m"?, "http.server"?), ("next"?, "dev"?, _):
                return .server
            case ("curl"?, _, _), ("wget"?, _, _), ("ssh"?, _, _), ("ping"?, _, _): return .network
            case ("psql"?, _, _), ("sqlite3"?, _, _), ("mysql"?, _, _), ("redis-cli"?, _, _): return .database
            case ("rm"?, _, _), ("rmdir"?, _, _), ("trash"?, _, _): return .delete
            case ("mkdir"?, _, _), ("cp"?, _, _), ("mv"?, _, _), ("touch"?, _, _), ("chmod"?, _, _), ("ln"?, _, _):
                return .files
            case ("cat"?, _, _), ("head"?, _, _), ("tail"?, _, _), ("sed"?, "-n"?, _), ("less"?, _, _):
                return .read
            case ("rg"?, _, _), ("grep"?, _, _), ("find"?, _, _), ("fd"?, _, _), ("ls"?, _, _): return .search
            default: continue
            }
        }
        return nil
    }
}

extension ToolCall {
    public var kind: ToolKind {
        ToolKind.classify(name: name.lowercased(), command: input?["command"]?.string)
    }
}

extension ToolCard {
    public static func groupKind(_ cards: [ToolCard]) -> ToolKind {
        guard let first = cards.first?.call.kind,
              cards.dropFirst().allSatisfy({ $0.call.kind == first }) else { return .generic }
        return first
    }
}

extension Approval {
    public var kind: ToolKind {
        let name: String
        if let bridge = BridgeTool.allCases.first(where: { ToolSummary.mcpTitle($0.qualifiedName) == tool }) {
            name = bridge.qualifiedName
        } else if !ToolSummary.isMCP(tool), let separator = tool.firstRange(of: ": ") {
            // Approval records store the human-readable MCP title instead of the wire name.
            let server = String(tool[..<separator.lowerBound])
            let verb = String(tool[separator.upperBound...]).replacing(" ", with: "_")
            name = BridgeTool.qualifiedName(server: server, tool: verb)
        } else {
            name = tool
        }
        return ToolKind.classify(name: name.lowercased(), command: detail ?? summary)
    }
}

private enum ShellWords {
    /// Read only enough shell syntax to recognize command words. Unsupported syntax falls back to the shell icon.
    static func parse(_ command: String) -> [[String]]? {
        var parts: [[String]] = []
        var words: [String] = []
        var word: String?
        var wordIsPlain = true
        var quote: Character?
        var needsCommand = false
        var needsRedirectTarget = false
        var index = command.startIndex

        func finishWord() {
            guard let word else { return }
            if needsRedirectTarget { needsRedirectTarget = false }
            else { words.append(word) }
            resetWord()
        }

        func resetWord() {
            word = nil
            wordIsPlain = true
        }

        func append(_ character: Character) {
            if word == nil { word = "" }
            word?.append(character)
        }

        while index < command.endIndex {
            let character = command[index]
            command.formIndex(after: &index)
            let next = index < command.endIndex ? command[index] : nil

            if character == "\\" && quote != "'" {
                guard let next else { return nil }
                if quote == "\"" && !["\"", "\\", "$", "`", "\n"].contains(next) {
                    word?.append(character)
                    continue
                }
                command.formIndex(after: &index)
                if next != "\n" {
                    wordIsPlain = false
                    append(next)
                }
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil }
                else if activeQuote == "\"" && (character == "`" || (character == "$" && next == "(")) { return nil }
                else { word?.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                wordIsPlain = false
                if word == nil { word = "" }
            } else if character == "<" || character == ">" || (character == "&" && next == ">") {
                if !needsRedirectTarget, wordIsPlain, let word, !word.isEmpty,
                   word.utf8.allSatisfy({ (48...57).contains($0) }) {
                    resetWord()
                } else {
                    finishWord()
                }
                guard !needsRedirectTarget, character != "<" || next != "<" else { return nil }
                if (character == ">" && (next == ">" || next == "&")) || character == "&" {
                    command.formIndex(after: &index)
                }
                needsRedirectTarget = true
            } else if character.isNewline || [";", "|", "&"].contains(character) {
                finishWord()
                guard !needsRedirectTarget else { return nil }
                if words.isEmpty && character.isNewline { continue }
                guard !words.isEmpty, character != "&" || next == "&" else { return nil }
                parts.append(words)
                words.removeAll()
                if (character == "&" || character == "|") && next == character {
                    command.formIndex(after: &index)
                }
                needsCommand = character == "&" || character == "|"
            } else if character.isWhitespace {
                finishWord()
            } else if ["(", ")", "`"].contains(character) || (character == "#" && word == nil) {
                return nil
            } else {
                append(character)
            }
        }

        finishWord()
        guard quote == nil, !needsRedirectTarget, !needsCommand || !words.isEmpty else { return nil }
        if !words.isEmpty { parts.append(words) }
        return parts
    }
}
