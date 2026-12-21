import Foundation
import Testing
@testable import ParabolicKit

@Suite struct TurnChangesTests {
    private func edit(_ id: String, _ path: String, failed: Bool = false, name: String = "Edit") -> TranscriptEntry {
        let call = ToolCall(id: id, name: name, inputJSON: #"{"file_path":"\#(path)"}"#, summary: "")
        return .item(.tool(ToolCard(call: call, result: ToolResult(output: "", isError: failed))))
    }

    /// A Codex file change: each path with its kind and diff.
    private func patch(_ id: String, _ changes: [(String, String, String)]) -> TranscriptEntry {
        let input = JSONValue.array(changes.map {
            .object(["path": .string($0.0), "kind": .string($0.1), "diff": .string($0.2)])
        })
        let call = ToolCall(id: id, name: "Edit", inputJSON: input.compactText, summary: "")
        return .item(.tool(ToolCard(call: call, result: ToolResult(output: "", isError: false))))
    }

    private func end(_ id: String) -> TranscriptEntry { .item(.turnEnd(id: id, summary: TurnSummary(finalText: ""))) }

    @Test func eachTurnListsOnlyWhatItWroteAndWhatSucceeded() {
        let turns = TurnChanges.byEndRow(of: [
            edit("1", "/p/a.swift"), edit("2", "/p/b.swift", failed: true), edit("3", "/p/a.swift"), end("t1"),
            edit("4", "/p/r.swift", name: "Read"), end("t2"),
            edit("5", "/p/c.swift"), .item(.failure(id: "f", message: "boom")),
            edit("6", "/p/running.swift"),
        ])
        #expect(turns["t1"]?.files.map(\.path) == ["/p/a.swift"])
        #expect(turns["t2"] == nil)
        #expect(turns["f"]?.files.map(\.path) == ["/p/c.swift"])
        #expect(turns.count == 2)
    }

    @Test func groupedAndSubagentEditsCount() {
        func card(_ id: String, _ path: String, children: [ToolCard] = [], name: String = "Edit") -> ToolCard {
            ToolCard(call: ToolCall(id: id, name: name, inputJSON: #"{"file_path":"\#(path)"}"#, summary: ""),
                     result: ToolResult(output: "", isError: false), children: children)
        }
        let turns = TurnChanges.byEndRow(of: [
            .toolGroup([card("1", "/p/a"), card("2", "/p/b")]),
            .item(.tool(card("3", "", children: [card("4", "/p/c")], name: "Task"))),
            end("t"),
        ])
        #expect(turns["t"]?.files.map(\.path) == ["/p/a", "/p/b", "/p/c"])
    }

    @Test func completedTurnListsEditsEvenWhenStepsAreFolded() throws {
        let steps = try #require(StepRun([
            edit("1", "/p/a"),
            .toolGroup([
                ToolCard(call: ToolCall(id: "2", name: "Edit",
                                        inputJSON: #"{"file_path":"/p/b"}"#, summary: ""),
                         result: ToolResult(output: "", isError: false)),
            ]),
        ]))
        let turns = TurnChanges.byEndRow(of: [.steps(steps), end("t")])
        #expect(turns["t"]?.files.map(\.path) == ["/p/a", "/p/b"])
    }

    @Test func countsComeFromTheDiffsThatCameWithTheEdits() {
        let turns = TurnChanges.byEndRow(of: [
            patch("1", [("/p/new", "add", "one\ntwo\n"), ("/p/old", "delete", "gone\n")]),
            patch("2", [("/p/mod", "update", "@@ -1,2 +1,2 @@\n keep\n-was\n+is\n+more\n")]),
            patch("3", [("/p/mod", "update", "@@ -9 +9,0 @@\n-- a dash line\n")]),
            end("t"),
        ])
        #expect(turns["t"]?.files.map(\.counts) == [
            TurnChanges.Counts(additions: 2, deletions: 0),
            TurnChanges.Counts(additions: 0, deletions: 1),
            TurnChanges.Counts(additions: 2, deletions: 2),
        ])
    }

    @Test func countsAreLeftOutWhenAnyEditOfTheFileHadNoDiff() {
        let turns = TurnChanges.byEndRow(of: [
            patch("1", [("/p/a", "update", "@@ -1 +1 @@\n-x\n+y\n")]), edit("2", "/p/a"), edit("3", "/p/b"), end("t"),
        ])
        #expect(turns["t"]?.files.map(\.counts) == [nil, nil])
    }

    @Test func filesSharingANameShowTheirFolder() {
        let files = [TurnChanges.File(path: "/p/src/a.swift"), TurnChanges.File(path: "/p/test/a.swift"),
                     TurnChanges.File(path: "/p/b.swift")]
        #expect(files.map { TurnChanges.label($0, among: files).folder } == ["src", "test", nil])
        #expect(TurnChanges.label(files[2], among: files).name == "b.swift")
    }

    @Test func aCodexTurnFromTheCaptureListsItsFile() throws {
        let folder = CodexFixture.folder("filechange")
        let transcript = Transcript(replaying: try CodexFixture.events("file-change.jsonl", folder: folder))
        let files = TurnChanges.byEndRow(of: transcript.items.map(TranscriptEntry.item)).values.flatMap(\.files)
        #expect(files == [TurnChanges.File(path: "\(folder)/notes.txt", counts: TurnChanges.Counts(additions: 1, deletions: 0))])
    }
}
