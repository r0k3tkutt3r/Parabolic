import Foundation
import Testing
@testable import ParabolicKit

/// The `@` picker's file list and its ranking.
@Suite struct FileMentionTests {
    static let paths = [
        "README.md",
        "Sources/ParabolicKit/AgentStore.swift",
        "Sources/ParabolicKit/Claude/ClaudeEventParser.swift",
        "Sources/ParabolicKit/Model.swift",
        "Sources/ParabolicKit/ModelCatalog.swift",
        "parser/notes.txt",
        "Tests/ParabolicKitTests/AgentStoreTests.swift",
    ]

    @Test func lettersInOrderMatchAndOthersDont() {
        #expect(FuzzyMatch.score("agst", "Sources/ParabolicKit/AgentStore.swift") != nil)
        #expect(FuzzyMatch.score("tsga", "Sources/ParabolicKit/AgentStore.swift") == nil)
        #expect(FuzzyMatch.score("AGENT", "AgentStore.swift") != nil, "case doesn't matter")
    }

    @Test func theFilesOwnNameCountsMoreThanItsFolders() {
        #expect(FuzzyMatch.rank("parser", in: Self.paths).first == "Sources/ParabolicKit/Claude/ClaudeEventParser.swift")
    }

    @Test func aRunOfLettersBeatsTheSameLettersScattered() {
        #expect(FuzzyMatch.rank("store", in: ["Sources/s_t_o_r_e.swift", "AgentStore.swift"]) == ["AgentStore.swift", "Sources/s_t_o_r_e.swift"])
    }

    @Test func ofEqualMatchesTheShorterPathComesFirst() {
        #expect(FuzzyMatch.rank("model", in: Self.paths).prefix(2) == ["Sources/ParabolicKit/Model.swift", "Sources/ParabolicKit/ModelCatalog.swift"])
        #expect(FuzzyMatch.rank("agentstore", in: Self.paths) == ["Sources/ParabolicKit/AgentStore.swift", "Tests/ParabolicKitTests/AgentStoreTests.swift"])
    }

    @Test func anEmptyQueryKeepsTheListAndALimitCutsIt() {
        #expect(FuzzyMatch.rank("", in: Self.paths, limit: 2) == Array(Self.paths.prefix(2)))
        #expect(FuzzyMatch.rank("s", in: Self.paths, limit: 3).count == 3)
    }

    @Test func aRepositoryListsWhatGitTracksAndWouldTrack() async throws {
        let folder = try temporaryRoot()
        try make(folder, ["a.swift", "Sources/b.swift", "build/out.o", ".hidden/c.txt"])
        try "build/\n".write(to: folder.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try git(["init", "-q"], in: folder)
        try git(["add", "a.swift"], in: folder)
        #expect(await FileIndex.files(in: folder) == [".gitignore", ".hidden/c.txt", "Sources/b.swift", "a.swift"],
                "tracked and untracked, not ignored")
    }

    @Test func aReopenedIndexSeesCreatedRenamedAndDeletedFiles() async throws {
        let folder = try temporaryRoot()
        try git(["init", "-q"], in: folder)
        try make(folder, ["original.swift"])
        try git(["add", "original.swift"], in: folder)
        #expect(await FileIndex.files(in: folder) == ["original.swift"])

        try make(folder, ["new.swift"])
        #expect(await FileIndex.files(in: folder) == ["new.swift", "original.swift"])

        let renamed = folder.appending(path: "renamed.swift")
        try FileManager.default.moveItem(at: folder.appending(path: "original.swift"), to: renamed)
        #expect(await FileIndex.files(in: folder) == ["new.swift", "renamed.swift"])

        try git(["add", "renamed.swift"], in: folder)
        try FileManager.default.removeItem(at: renamed)
        #expect(await FileIndex.files(in: folder) == ["new.swift"])
    }

    @Test func aPlainFolderIsWalkedPastHiddenFoldersAndDependencies() async throws {
        let folder = try temporaryRoot()
        try make(folder, ["a.swift", "Sources/b.swift", ".git-like/c.txt", "node_modules/x/index.js", ".env"])
        #expect(await FileIndex.files(in: folder) == [".env", "Sources/b.swift", "a.swift"])
        #expect(await FileIndex.files(in: folder, limit: 1).count == 1)
    }

    private func make(_ folder: URL, _ paths: [String]) throws {
        for path in paths {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
    }

    @Test func theWordAtTheCaretIsAMentionOnlyWhenItStartsWithAt() {
        #expect(FileMention.typing(in: "look at @Sources/Mo", caret: 19)?.query == "Sources/Mo")
        #expect(FileMention.typing(in: "look at @", caret: 9)?.query == "")
        #expect(FileMention.typing(in: "mail me@example.com", caret: 19) == nil, "an address isn't a mention")
        #expect(FileMention.typing(in: "@a and more", caret: 11) == nil, "the caret is past the mention")
        #expect(FileMention.typing(in: "see @ab and @cd", caret: 7)?.query == "ab", "a mention before the caret's end is edited in place")
        #expect(FileMention.typing(in: "", caret: 0) == nil)
    }

    @Test func pickingAFileReplacesTheMentionAndMovesTheCaretPastIt() throws {
        let text = "read @par and fix"
        let mention = try #require(FileMention.typing(in: text, caret: 9))
        let done = mention.inserting("parser/notes.txt", into: text)
        #expect(done.text == "read @parser/notes.txt and fix", "the space after it is already there")
        #expect(done.caret == 23)
        #expect((done.text as NSString).substring(to: done.caret) == "read @parser/notes.txt ")
        let atEnd = mention.inserting("parser/notes.txt", into: "read @par")
        #expect(FileMention.typing(in: atEnd.text, caret: atEnd.caret) == nil)
    }

    @Test func aPathWithSpacesIsQuoted() throws {
        let mention = try #require(FileMention.typing(in: "@my", caret: 3))
        #expect(mention.inserting("my notes.md", into: "@my").text == "@\"my notes.md\" ")
    }
}
