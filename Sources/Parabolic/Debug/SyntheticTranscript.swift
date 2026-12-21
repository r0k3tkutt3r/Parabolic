#if DEBUG
import Foundation
import ParabolicKit

/// A 2,000-row transcript for scroll-performance checks (SPEC M3). Its mix of prose, markdown,
/// code, tool cards and turn ends matches a real session, so the scroll exercises every row type.
enum SyntheticTranscript {
    static let turns = 400
    /// Scrolls the open transcript to the other end over 20 seconds, for Instruments' Animation Hitches.
    static let scrollSweep = Notification.Name("ParabolicScrollSweep")

    static func addAgent(to store: AgentStore) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "parabolic-synthetic", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.createAgent(harness: .claude, model: "haiku", folder: folder,
                          name: "Synthetic \(turns * 5)", replaying: events())
    }

    static func events() -> [AgentEvent] {
        (0..<turns).flatMap { turn -> [AgentEvent] in
            let tool = ToolCall(id: "t\(turn)", name: ["Bash", "Read", "Edit", "Grep"][turn % 4], inputJSON: "{}",
                                summary: ["swift test --filter Parser", "Sources/Kit/Store.swift",
                                          "Sources/Kit/Parser.swift", "parseEvent in Sources/"][turn % 4])
            return [
                .userMessage(id: "u\(turn)", text: userText(turn)),
                .assistantMessage(id: "a\(turn)", text: assistantText(turn)),
                .toolStarted(tool),
                .toolFinished(id: tool.id, result: ToolResult(output: toolOutput(turn), isError: turn % 9 == 0)),
                .turnCompleted(TurnSummary(finalText: "", costUSD: Double(turn % 7) * 0.013 + 0.004,
                                           durationMs: 2_000 + (turn * 731) % 60_000)),
            ]
        } + longTurn() + failedTurn()
    }

    /// A 30-line paste and a turn of 20 steps, one of them failed: what folding and width are for.
    private static func longTurn() -> [AgentEvent] {
        let paste = (1...30).map { "\($0)  let value\($0) = parse(line: \($0))" }.joined(separator: "\n")
        let steps = (1...20).flatMap { step -> [AgentEvent] in
            let name = ["Read", "Bash", "Edit", "Grep"][step % 4]
            let input = name == "Edit" ? #"{"file_path":"Sources/Kit/File\#(step % 3).swift"}"# : "{}"
            let call = ToolCall(id: "long\(step)", name: name, inputJSON: input, summary: "step \(step)")
            return [.toolStarted(call),
                    .toolFinished(id: call.id, result: ToolResult(output: toolOutput(step), isError: step == 11))]
        }
        return [.userMessage(id: "long-u", text: paste)] + steps
            + [.assistantMessage(id: "long-a", text: assistantText(1)),
               .turnCompleted(TurnSummary(finalText: "", durationMs: 38_000))]
    }

    private static func failedTurn() -> [AgentEvent] {
        [.userMessage(id: "fail-u", text: "Run the whole suite once more."),
         .turnFailed("Claude exited (status 1):\nAPI Error: Unable to connect to API (ECONNREFUSED)")]
    }

    private static func userText(_ turn: Int) -> String {
        [
            "Rename the parser and update the call sites.",
            "Why does the second test fail only on CI? It passes locally every time I run it.",
            "Ok, ship it.",
            "Can you add a test for the empty-input case, and make sure the error message names the file?",
        ][turn % 4]
    }

    private static func assistantText(_ turn: Int) -> String {
        switch turn % 5 {
        case 0:
            return "I'll start by finding every call site of `parseEvent`, then rename it in one pass."
        case 1:
            return """
            The failure comes from **ordering**: the test assumes the directory listing is sorted, and \
            CI's filesystem returns entries in creation order.

            - `Store.load()` reads `contentsOfDirectory`
            - The test compares against a sorted fixture
            - Locally, APFS happens to return them sorted

            I'll sort in `load()` so the order is defined rather than incidental.
            """
        case 2:
            return """
            ## Change

            ```swift
            let files = try FileManager.default
                .contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            ```

            That keeps the call site unchanged.
            """
        case 3:
            return """
            | File | Change |
            | --- | --- |
            | `Parser.swift` | rename |
            | `Store.swift` | sort entries |

            > Both edits are behavior-preserving except the sort, which fixes the flake.
            """
        default:
            return String(repeating: "Done. The suite passes and the build is clean. ", count: 1 + turn % 6)
        }
    }

    private static func toolOutput(_ turn: Int) -> String {
        (0..<(3 + turn % 12)).map { "Sources/Kit/File\($0).swift:\($0 * 7 + 3): match \(turn)" }.joined(separator: "\n")
    }
}
#endif
