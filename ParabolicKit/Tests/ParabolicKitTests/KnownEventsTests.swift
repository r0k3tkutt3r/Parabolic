import Foundation
import Testing
@testable import ParabolicKit

/// Events that reached transcripts as "Unrecognized event", both as they arrive and as logs saved them.
@Suite struct KnownEventsTests {
    private static let dir = Fixture.claudeDir.appending(path: "../saved-unknown").standardized

    private static func raw(_ name: String) throws -> [String] {
        try String(contentsOf: dir.appending(path: name), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private static let steps = [
        "View Image shots/a.png", "View Image /tmp/b.jpg",
        "WebSearch https://example.com/docs", "WebSearch site:example.com granite ...",
    ]

    private static func describe(_ items: [TranscriptItem]) -> [String] {
        items.map { item in
            switch item {
            case .tool(let card): "\(card.call.name) \(card.call.summary)" + (card.result?.isError == false ? "" : " unfinished")
            case .unknown(_, let type, _): "unknown \(type)"
            default: item.id
            }
        }
    }

    private static func live() throws -> [AgentEvent] {
        var codex = CodexEventParser(folder: "/work")
        var claude = ClaudeEventParser()
        return try raw("codex.jsonl").flatMap { codex.parse(try #require(CodexLine($0))) }
            + raw("claude.jsonl").flatMap { claude.parse(line: $0) }
    }

    /// What an older build saved: it dropped `item/started` for these and kept the rest as unknown.
    private static func saved(_ name: String) throws -> [AgentEvent] {
        try raw(name).filter { !$0.contains(#""method":"item/started""#) }.map { .unknown(type: "saved", raw: $0) }
    }

    private static func log(_ events: [AgentEvent]) throws -> EventLog {
        let log = EventLog(url: try temporaryRoot().appending(path: "log.jsonl"))
        log.append(contentsOf: events)
        return log
    }

    @Test func liveEventsBecomeOneStepEach() throws {
        #expect(Self.describe(Transcript(replaying: try Self.live()).items) == Self.steps)
    }

    @Test func savedUnknownEventsReadAsTheStepsTheyWere() throws {
        let log = try Self.log(Self.saved("codex.jsonl") + Self.saved("claude.jsonl"))
        let onDisk = try Data(contentsOf: log.url)
        #expect(Self.describe(Transcript(replaying: log.read(folder: "/work")).items) == Self.steps)
        #expect(try Data(contentsOf: log.url) == onDisk)
    }

    @Test func aRewoundLogReplaysToTheSameRows() throws {
        let image = try Self.saved("codex.jsonl")[0]
        let drift = AgentEvent.unknown(type: "thread/brandNew", raw: #"{"method":"thread/brandNew","params":{}}"#)
        let quiet = try Self.saved("claude.jsonl")[0]
        let log = try Self.log([
            .userMessage(id: "u0", text: "a", attachments: nil), quiet, .assistantMessage(id: "m", text: "b"), image,
            .userMessage(id: "u1", text: "c", attachments: nil), quiet, .turnFailed("d"), .rewound(toItem: "u1"),
            .userMessage(id: "u2", text: "e", attachments: nil), drift,
        ])
        #expect(Self.describe(Transcript(replaying: log.read(folder: "/work")).items)
                == ["u0", "m", "View Image shots/a.png", "u2", "unknown thread/brandNew"])
    }

    /// A fresh parser can't know where the turn stood.
    @Test func aRereadLineSetsNoStatus() throws {
        let line = #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"hi"}]}}"#
        let log = try Self.log([.unknown(type: "assistant", raw: line)])
        #expect(log.read().map(label) == ["message m:0 hi"])
    }

    @MainActor @Test func aReopenedAgentNamesItsImagesFromItsFolder() throws {
        let root = try temporaryRoot(), folder = root.appending(path: "p").standardizedFileURL
        let raw = #"{"method":"item/completed","params":{"item":{"type":"imageView","id":"i","path":"FOLDER/a.png"},"threadId":"t","turnId":"u"}}"#
            .replacing("FOLDER", with: folder.path)
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .codex, model: "m", folder: folder,
                                      replaying: [.unknown(type: "item/imageView", raw: raw)])
        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(Self.describe(reopened.transcript.items) == ["View Image a.png"])
        let fork = try #require(store.fork(agent.id))
        #expect(Self.describe(fork.transcript.items).first == "View Image a.png")
    }
}
