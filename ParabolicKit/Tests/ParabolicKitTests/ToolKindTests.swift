import Testing
@testable import ParabolicKit

@Suite struct ToolKindTests {
    private static let shellExamples: [(String, ToolKind)] = [
        ("swift test", .test), ("npm test", .test), ("pytest", .test), ("jest", .test), ("vitest", .test),
        ("cargo test", .test), ("go test", .test), ("make test", .test),
        ("swift build", .build), ("xcodebuild", .build), ("make", .build), ("cargo build", .build),
        ("tsc", .build), ("npm run build", .build),
        ("npm install", .install), ("pnpm add package", .install), ("pip install package", .install),
        ("pip3 install package", .install), ("brew install package", .install), ("cargo add package", .install),
        ("git status", .versionControl), ("gh pr list", .versionControl), ("but status", .versionControl),
        ("npm run dev", .server), ("vite", .server), ("python -m http.server", .server), ("next dev", .server),
        ("python3 -m http.server", .server),
        ("curl example.com", .network), ("wget example.com", .network), ("ssh host", .network), ("ping host", .network),
        ("psql", .database), ("sqlite3", .database), ("mysql", .database), ("redis-cli", .database),
        ("rm file", .delete), ("rmdir directory", .delete), ("trash file", .delete),
        ("mkdir directory", .files), ("cp a b", .files), ("mv a b", .files), ("touch file", .files),
        ("chmod 644 file", .files), ("ln a b", .files),
        ("cat file", .read), ("head file", .read), ("tail file", .read), ("sed -n '1p' file", .read), ("less file", .read),
        ("rg needle", .search), ("grep needle file", .search), ("find .", .search), ("fd name", .search), ("ls", .search),
        ("cd app && npm test | tail", .test),
        ("make test 2>&1 | tail -5", .test),
        ("npm test > out.log 2>&1", .test),
        ("rg foo 2>/dev/null", .search),
        ("npm >> 'out | log' test", .test),
        ("rg foo < input &> output", .search),
        (#"npm "2">out test"#, .shell),
        ("CI=1 sudo env MODE=test time nohup /usr/bin/git status", .versionControl),
        ("false || make test", .test),
        ("echo 'a && git; rg | cat || ls'; npm test", .test),
        (#"echo "a && git; rg | cat || ls" && npm test"#, .test),
        (#"echo \; git status | rg needle"#, .search),
        ("/bin/bash -lc 'cd app && npm test | tail'", .test),
        ("/bin/zsh -lc 'git status; rg needle'", .versionControl),
        (#"bash -lc 'rg '\''needle'\'' file'"#, .search),
        ("", .shell), ("echo hello", .shell), ("git status &&", .shell), ("git status | | tail", .shell),
        ("git status; echo 'unterminated", .shell), ("echo $(git status)", .shell),
        ("rg foo <<EOF\nfoo\nEOF", .shell), ("rg foo <(cat file)", .shell), ("rg foo >(cat)", .shell),
        ("make test >", .shell), ("make test > | tail", .shell), ("make test <>log", .shell),
    ]

    @Test(arguments: shellExamples)
    func shellCommand(command: String, expected: ToolKind) {
        let input = JSONValue.object(["command": .string(command)])
        for name in ["Bash", "Shell", "command_execution"] {
            let call = ToolCall(id: "1", name: name, inputJSON: input.compactText, summary: "display only")
            #expect(call.kind == expected, "\(name): \(command)")
        }
    }

    private static let toolExamples: [(String, ToolKind)] = [
        ("Read", .read), ("Write", .write), ("Edit", .edit), ("MultiEdit", .edit), ("NotebookEdit", .edit),
        ("Grep", .search), ("Glob", .search), ("LS", .search),
        ("WebFetch", .web), ("WebSearch", .web), ("View Image", .read), ("Task", .agent), ("Agent", .agent),
        ("TodoWrite", .checklist), ("TaskCreate", .checklist), ("TaskUpdate", .checklist),
        ("TaskList", .checklist), ("TaskGet", .checklist), ("Goal", .checklist),
        ("Compact", .compact), ("Review", .review), ("CustomTool", .generic),
        ("mcp__parabolic__send_message", .send), ("mcp__parabolic__spawn_agent", .spawnAgent),
        ("mcp__parabolic__list_agents", .conversation), ("mcp__parabolic__read_transcript", .conversation),
        ("mcp__parabolic__open_pane", .pane), ("mcp__parabolic__rename_session", .edit),
        ("mcp__parabolic__browser_navigate", .browser), ("mcp__parabolic__browser_read", .browser),
        ("mcp__parabolic__browser_snapshot", .browser), ("mcp__parabolic__browser_click", .click),
        ("mcp__parabolic__browser_type", .type), ("mcp__parabolic__browser_eval", .evaluate),
        ("mcp__parabolic__browser_screenshot", .screenshot),
        ("mcp__service__search_files", .search), ("mcp__service__find_file", .search), ("mcp__service__query_db", .search),
        ("mcp__service__get_file", .read), ("mcp__service__list_files", .read),
        ("mcp__service__read_file", .read), ("mcp__service__fetch_file", .read),
        ("mcp__service__create_file", .compose), ("mcp__service__add_file", .compose),
        ("mcp__service__write_file", .compose), ("mcp__service__update_file", .compose),
        ("mcp__service__edit_file", .compose), ("mcp__service__delete_file", .delete),
        ("mcp__service__remove_file", .delete), ("mcp__service__send_file", .send),
        ("mcp__service__reply_message", .send), ("mcp__service__send_message", .send),
        ("mcp__service__get_screenshot", .screenshot), ("mcp__search__unknown", .mcp),
    ]

    @Test(arguments: toolExamples)
    func namedTool(name: String, expected: ToolKind) {
        let call = ToolCall(id: "1", name: name, inputJSON: "{}", summary: "")
        #expect(call.kind == expected)
        let approval = Approval(id: ApprovalID("1"), tool: ToolSummary.mcpTitle(name) ?? name, summary: "")
        #expect(approval.kind == expected)
    }

    @Test func approvalUsesFullCommand() {
        let approval = Approval(id: ApprovalID("1"), tool: "Shell", summary: "cd app", detail: "cd app\nmake test")
        #expect(approval.kind == .test)
    }

    @Test func groupUsesSharedKindOrGenericFallback() {
        func card(_ command: String) -> ToolCard {
            let input = JSONValue.object(["command": .string(command)])
            return ToolCard(call: ToolCall(id: command, name: "Bash", inputJSON: input.compactText, summary: command))
        }
        #expect(ToolCard.groupKind([card("git status"), card("gh pr list")]) == .versionControl)
        #expect(ToolCard.groupKind([card("git status"), card("make test")]) == .generic)
    }
}
