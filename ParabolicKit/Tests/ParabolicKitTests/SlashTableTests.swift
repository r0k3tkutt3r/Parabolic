import Foundation
import Testing
@testable import ParabolicKit

@Suite struct SlashTableTests {
    struct Seed: Sendable {
        let typed: String
        let set: HarnessKind
        let target: HarnessKind
        let action: SlashAction
    }

    /// Every seeded command on every harness, typed under its own name there.
    static let seeds: [Seed] = [
        Seed(typed: "/clear", set: .claude, target: .claude, action: .app(.clear)),
        Seed(typed: "/clear", set: .codex, target: .codex, action: .app(.clear)),
        Seed(typed: "/compact", set: .claude, target: .claude, action: .passthrough("/compact")),
        Seed(typed: "/compact", set: .codex, target: .codex, action: .rpc(.compact)),
        Seed(typed: "/model", set: .claude, target: .claude, action: .app(.model)),
        Seed(typed: "/model", set: .codex, target: .codex, action: .app(.model)),
        Seed(typed: "/review", set: .claude, target: .claude, action: .passthrough("/review")),
        Seed(typed: "/review", set: .codex, target: .codex, action: .rpc(.review)),
        Seed(typed: "/init", set: .claude, target: .claude, action: .passthrough("/init")),
        Seed(typed: "/status", set: .claude, target: .claude, action: .app(.status)),
        Seed(typed: "/status", set: .codex, target: .codex, action: .app(.status)),
        Seed(typed: "/cost", set: .claude, target: .claude, action: .passthrough("/usage")),
        Seed(typed: "/usage", set: .codex, target: .codex, action: .app(.usage)),
        Seed(typed: "/help", set: .claude, target: .claude, action: .app(.help)),
        Seed(typed: "/help", set: .codex, target: .codex, action: .app(.help)),
        // A name only the picked set has runs the target's equivalent.
        Seed(typed: "/reset", set: .claude, target: .codex, action: .app(.clear)),
        Seed(typed: "/cost", set: .claude, target: .codex, action: .app(.usage)),
        Seed(typed: "/compact", set: .claude, target: .codex, action: .rpc(.compact)),
        Seed(typed: "/compact", set: .codex, target: .claude, action: .passthrough("/compact")),
        Seed(typed: "/usage", set: .codex, target: .claude, action: .passthrough("/usage")),
    ]

    @Test(arguments: seeds) func aCommandRunsTheTargetsOwnAction(_ seed: Seed) {
        #expect(SlashTable.bundled.match(seed.typed, set: seed.set, target: seed.target)?.action == seed.action)
    }

    @Test func initOnCodexIsWrittenOutBecauseItsServerHasNoSuchMethod() throws {
        guard case .prompt(let text)? = SlashTable.bundled.match("/init", set: .claude, target: .codex)?.action else {
            Issue.record("not a prompt")
            return
        }
        #expect(text.contains("AGENTS.md"))
    }

    @Test(arguments: HarnessKind.allCases) func resumeIsParabolicsOwn(target: HarnessKind) {
        #expect(SlashTable.bundled.match("/resume", set: .claude, target: target)?.action == .app(.resume))
    }

    @Test(arguments: HarnessKind.allCases) func theConnectionCommandsOpenTheirListFromEitherHarness(target: HarnessKind) {
        #expect(SlashTable.bundled.match("/mcp", set: .claude, target: target)?.action == .app(.mcp))
        #expect(SlashTable.bundled.match("/plugins", set: .codex, target: target)?.action == .app(.plugin))
        #expect(AppCommand.mcp.composerRequest == .openConnections(.servers))
        #expect(AppCommand.plugin.composerRequest == .openConnections(.plugins))
    }

    @Test func everySeededCommandHasANameAndActionOnEveryHarness() {
        #expect(SlashTable.bundled.commands.map(\.id)
                == ["clear", "compact", "model", "review", "init", "status", "cost", "resume", "mcp", "plugin", "help"])
        for command in SlashTable.bundled.commands {
            for kind in HarnessKind.allCases {
                #expect(command.names[kind]?.isEmpty == false && command.actions[kind] != nil, "\(command.id) on \(kind)")
            }
            #expect(!command.summary.isEmpty)
        }
    }

    @Test func ordinaryTextIsNotACommand() {
        let table = SlashTable.bundled
        for text in ["compact", "/Users/me/notes.txt is broken", "/my-skill go", "/comp", "please /compact", "/", "/compact/x"] {
            #expect(table.match(text, set: .claude, target: .codex) == nil, "\(text)")
        }
    }

    @Test func attachmentsTurnRecognizedCommandsIntoMessages() {
        let table = SlashTable.bundled
        let typed = " /usage now "
        #expect(table.submission(typed, hasAttachments: true, set: .claude, target: .codex)
                == .messageWithCommand)
        #expect(table.submission(typed, hasAttachments: false, set: .claude, target: .codex)
                == table.match(typed, set: .claude, target: .codex).map(SlashTable.Submission.command))
        #expect(table.submission("/unrecognized", hasAttachments: true, set: .claude, target: .codex)
                == .message)
    }

    @Test func argumentsAreEverythingAfterTheName() {
        let match = SlashTable.bundled.match("  /Review the parser\nand its tests ", set: .claude, target: .codex)
        #expect(match?.id == "review")
        #expect(match?.arguments == "the parser\nand its tests")
    }

    @Test func suggestionsUseTheNamesOfThePickedSet() {
        let table = SlashTable.bundled
        #expect(table.suggestions(for: "/co", set: .claude).map(\.name) == ["/compact", "/code-review", "/cost"])
        #expect(table.suggestions(for: "/co", set: .codex).map(\.name) == ["/compact"])
        #expect(table.suggestions(for: "/us", set: .claude).map(\.name) == ["/usage"], "a second name completes too")
        #expect(table.suggestions(for: "/", set: .claude).count == table.commands.count)
        #expect(table.suggestions(for: "/compact now", set: .claude).isEmpty, "past the name, it's arguments")
        #expect(table.suggestions(for: "hi", set: .claude).isEmpty)
    }

    @Test func aUsersFileChangesOnlyWhatItNames() throws {
        let json = #"""
        [{ "id": "compact", "actions": { "codex": { "prompt": "Summarize us." } } },
         { "id": "ship", "summary": "Ship it", "aliases": { "claude": "/ship" }, "actions": { "claude": { "prompt": "Ship." } } }]
        """#
        let table = try SlashTable.bundled.merging(Data(json.utf8))
        #expect(table.match("/compact", set: .claude, target: .codex)?.action == .prompt("Summarize us."))
        #expect(table.match("/compact", set: .claude, target: .claude)?.action == .passthrough("/compact"))
        #expect(table.match("/ship", set: .claude, target: .claude)?.action == .prompt("Ship."))
        #expect(table.match("/ship", set: .claude, target: .codex)?.action == .unsupported(""), "no action for Codex")
    }

    @Test(arguments: [#"[{ "id": "x", "actions": { "codex": { "rpc": "thread/explode" } } }]"#,
                      #"[{ "id": "x", "actions": { "codex": { "app": "clear", "prompt": "hi" } } }]"#,
                      #"[{ "id": "x", "actions": { "gemini": { "app": "clear" } } }]"#, "not json"])
    func aMistakeInAUsersFileIsAnError(json: String) {
        #expect(throws: (any Error).self) { try SlashTable.bundled.merging(Data(json.utf8)) }
    }
}

@MainActor @Suite struct CommandLibraryTests {
    @Test func anEditSavedWhileTheAppRunsApplies() async throws {
        let file = try temporaryRoot().appending(path: "slash-commands.json")
        let library = CommandLibrary(file: file)
        #expect(library.table == .bundled && library.problem == nil)
        // FSEvents starts a moment after the stream is created.
        try await Task.sleep(for: .milliseconds(300))

        // As editors save: a new file in the old one's place.
        try Data("not json".utf8).write(to: file, options: .atomic)
        await eventually({ library.problem != nil }, "the mistake is reported")

        try Data("[]".utf8).write(to: file, options: .atomic)
        await eventually({ library.problem == nil }, "the fixed file applies")
    }
}
