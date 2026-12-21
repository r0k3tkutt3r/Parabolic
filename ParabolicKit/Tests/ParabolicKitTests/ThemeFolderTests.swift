import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ThemeFolderTests {
    private func folder(trash: @escaping @Sendable (URL) throws -> Void = { _ in }) throws -> ThemeFolder {
        let url = URL.temporaryDirectory.appending(path: "themes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ThemeFolder(url: url, trash: trash)
    }

    private func mine() -> ThemeFile {
        var theme = ThemeFile.paper
        theme.name = "Mine"
        return theme
    }

    struct Boom: LocalizedError { var errorDescription: String? { "disk is full" } }

    @Test func aSavedThemeLoadsBack() throws {
        let folder = try folder()
        #expect(folder.save(mine()) == nil)
        let loaded = folder.load()
        #expect(loaded.themes == [mine()])
        #expect(loaded.problems.isEmpty)
    }

    @Test func malformedJSONIsReportedAndTheLastGoodCopyStays() throws {
        let folder = try folder()
        _ = folder.save(mine())
        let good = folder.load().themes
        try "{ \"name\": \"Mine\", \"colors\": ".write(to: folder.fileURL(for: "Mine"), atomically: true, encoding: .utf8)

        let loaded = folder.load(keeping: good)
        #expect(loaded.themes == good)
        let problem = try #require(loaded.problems.first)
        #expect(problem.kind == .unreadable)
        #expect(problem.fileName == "Mine.json")
        #expect(!problem.message.isEmpty)
    }

    @Test func aBrokenThemeWithNoEarlierCopyIsReportedNotListed() throws {
        let folder = try folder()
        try "not json".write(to: folder.fileURL(for: "Broken"), atomically: true, encoding: .utf8)
        let loaded = folder.load()
        #expect(loaded.themes.isEmpty)
        #expect(loaded.problems.map(\.theme) == ["Broken"])
    }

    @Test func aFileWithoutColorsNamesTheMissingSection() throws {
        let folder = try folder()
        try "{ \"name\": \"Empty\" }".write(to: folder.fileURL(for: "Empty"), atomically: true, encoding: .utf8)
        #expect(folder.load().problems.first?.message.contains("colors") == true)
    }

    @Test func aBadColorLoadsTheThemeButIsReported() throws {
        let folder = try folder()
        var theme = mine()
        theme.colors[.accent] = ColorPair(light: "teal", dark: "#E08A69")
        _ = folder.save(theme)
        let loaded = folder.load()
        #expect(loaded.themes.count == 1)
        #expect(loaded.problems.first?.kind == .badColors)
        #expect(loaded.problems.first?.message.contains("Accent") == true)
    }

    @Test func aFailedSaveIsReportedAndLeavesNothingBehind() throws {
        let missing = URL.temporaryDirectory.appending(path: "gone-\(UUID().uuidString)/inside/more", directoryHint: .isDirectory)
        // A file where the folder should be, so it can be neither created nor written into.
        try FileManager.default.createDirectory(at: missing.deletingLastPathComponent().deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: missing.deletingLastPathComponent())
        let problem = ThemeFolder(url: missing).save(mine())
        #expect(problem?.kind == .saveFailed)
        #expect(problem?.theme == "Mine")
        #expect(!FileManager.default.fileExists(atPath: missing.appending(path: "Mine.json").path))
    }

    @Test func aFailedTrashIsReportedAndKeepsTheFile() throws {
        let folder = try folder { _ in throw Boom() }
        _ = folder.save(mine())
        let problem = folder.trash("Mine")
        #expect(problem?.kind == .trashFailed)
        #expect(problem?.message == "disk is full")
        #expect(FileManager.default.fileExists(atPath: folder.fileURL(for: "Mine").path))
    }

    @Test func aSuccessfulTrashHandsTheFileToTheTrasher() throws {
        let moved = Locked<[URL]>([])
        let folder = try folder { moved.append($0) }
        _ = folder.save(mine())
        #expect(folder.trash("Mine") == nil)
        #expect(moved.value == [folder.fileURL(for: "Mine")])
    }

    // MARK: seeding

    @Test func seedingWritesTheMissingBuiltIns() throws {
        let folder = try folder()
        #expect(folder.seed([.orbit, .parabolic, .paper], outdated: false).isEmpty)
        #expect(folder.seed(outdated: false).isEmpty)
        #expect(folder.load().themes.map(\.name) == ["Orbit", "Parabolic", "Paper", "Matrix"])
    }

    @Test func aNewVersionRewritesAFileThatStillHoldsAnOlderShippedPalette() throws {
        let folder = try folder()
        let shipped = try #require(ThemeFile.retired.first { $0.name == "Parabolic" })
        _ = folder.save(shipped)
        _ = folder.seed(outdated: true)
        #expect(folder.load().themes.first { $0.name == "Parabolic" }?.colors == ThemeFile.parabolic.colors)
    }

    /// Every build so far wrote its own palette: the first themes, the redesign, the terminal colors,
    /// and then selection and text-on-accent.
    @Test(arguments: ["Parabolic", "Paper"])
    func everyPaletteAnEarlierBuildWroteIsRewritten(name: String) throws {
        let shipped = ThemeFile.retired.filter { $0.name == name }
        #expect(shipped.map(\.colors.count).sorted() == [24, 24, 32, 34])
        for old in shipped {
            let folder = try folder()
            _ = folder.save(old)
            _ = folder.seed(outdated: true)
            let now = ThemeFile.builtIn.first { $0.name == name }
            #expect(folder.load().themes.first { $0.name == name }?.colors == now?.colors)
        }
    }

    @Test func aNewVersionKeepsAFileTheUserEdited() throws {
        let folder = try folder()
        var edited = try #require(ThemeFile.retired.first { $0.name == "Paper" })
        edited.colors[.accent] = ColorPair(light: "#123456", dark: "#654321")
        _ = folder.save(edited)
        _ = folder.seed(outdated: true)
        #expect(folder.load().themes.first { $0.name == "Paper" }?.colors[.accent]?.light == "#123456")
    }

    @Test func seedingWithoutANewVersionTouchesNothing() throws {
        let folder = try folder()
        let shipped = try #require(ThemeFile.retired.first { $0.name == "Parabolic" })
        _ = folder.save(shipped)
        _ = folder.seed(outdated: false)
        #expect(folder.load().themes.first { $0.name == "Parabolic" }?.colors == shipped.colors)
    }

    @Test func seedingLeavesAnUnreadableBuiltInForTheUserToFix() throws {
        let folder = try folder()
        try "{ nope".write(to: folder.fileURL(for: "Paper"), atomically: true, encoding: .utf8)
        _ = folder.seed(outdated: true)
        #expect(try String(contentsOf: folder.fileURL(for: "Paper"), encoding: .utf8) == "{ nope")
    }

    @Test func builtInsListOrbitFirstThenParabolicPaperAndMatrix() {
        #expect(ThemeFile.builtIn.map(\.name) == ["Orbit", "Parabolic", "Paper", "Matrix"])
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func append<E>(_ element: E) where Value == [E] { lock.withLock { stored.append(element) } }
}
