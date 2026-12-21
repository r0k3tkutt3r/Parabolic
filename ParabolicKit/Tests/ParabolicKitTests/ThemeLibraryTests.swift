import Foundation
import Testing
@testable import ParabolicKit

@MainActor
@Suite struct ThemeLibraryTests {
    private struct Boom: LocalizedError { var errorDescription: String? { "no Trash here" } }

    private let root = URL.temporaryDirectory.appending(path: "library-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var themes: URL { root.appending(path: "Themes", directoryHint: .isDirectory) }

    private func library(trash: (@Sendable (URL) throws -> Void)? = nil) throws -> ThemeLibrary {
        let suite = "ThemeLibraryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let folder = ThemeFolder(url: themes, trash: trash ?? { try FileManager.default.removeItem(at: $0) })
        return ThemeLibrary(folder: folder, defaults: defaults, root: root)
    }

    /// Makes every write into the themes folder fail, as a full disk or a locked folder would.
    private func lock(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: themes.path)
    }

    private let pink = ColorPair(light: "#AA0066", dark: "#FF99CC")

    private func onDisk(_ name: String) throws -> ThemeFile {
        try JSONDecoder().decode(ThemeFile.self, from: Data(contentsOf: themes.appending(path: "\(name).json")))
    }

    @Test func aFirstLaunchListsTheBuiltInsWithNothingWrong() throws {
        let library = try library()
        #expect(library.themes.map(\.name) == ["Orbit", "Parabolic", "Paper", "Matrix"])
        #expect(library.problems.isEmpty)
    }

    @Test func anEditReachesDiskWhenItSettles() async throws {
        let library = try library()
        library.setColor(pink, for: .accent, in: "Paper")
        #expect(library.file(named: "Paper").colors[.accent] == pink)
        await library.finishSaving()
        #expect(try onDisk("Paper").colors[.accent] == pink)
    }

    @Test func aFailedSaveIsReportedKeptOnScreenAndCanBeRetried() async throws {
        let library = try library()
        try lock(true)
        library.setColor(pink, for: .accent, in: "Paper")
        await library.finishSaving()
        let problem = try #require(library.problems.first)
        #expect(problem.kind == .saveFailed && problem.theme == "Paper")
        library.reload()
        #expect(library.file(named: "Paper").colors[.accent] == pink)
        #expect(!library.retry(problem))

        try lock(false)
        #expect(library.retry(problem))
        #expect(library.problems.isEmpty)
        #expect(try onDisk("Paper").colors[.accent] == pink)
    }

    @Test func dismissingAFailedSaveGoesBackToWhatIsOnDisk() async throws {
        let library = try library()
        try lock(true)
        library.setColor(pink, for: .accent, in: "Paper")
        await library.finishSaving()
        library.dismiss(try #require(library.problems.first))
        #expect(library.problems.isEmpty)
        #expect(library.file(named: "Paper").colors[.accent] == ThemeFile.paper.colors[.accent])
        try lock(false)
    }

    @Test func aDuplicateThatCannotBeWrittenIsNotListed() throws {
        let library = try library()
        try lock(true)
        #expect(library.duplicate("Paper") == nil)
        #expect(library.themes.count == ThemeFile.builtIn.count)
        #expect(library.problems.first?.kind == .saveFailed)
        try lock(false)
    }

    @Test func aDuplicateNeverWritesOverAFileThatDoesNotRead() throws {
        let library = try library()
        try "{ half".write(to: themes.appending(path: "Paper Copy.json"), atomically: true, encoding: .utf8)
        library.reload()
        #expect(library.duplicate("Paper") == "Paper Copy 2")
        #expect(try String(contentsOf: themes.appending(path: "Paper Copy.json"), encoding: .utf8) == "{ half")
    }

    @Test func aFailedTrashKeepsTheThemeAndSaysSo() throws {
        let library = try library { _ in throw Boom() }
        let copy = try #require(library.duplicate("Paper"))
        #expect(!library.moveToTrash(copy))
        #expect(library.themes.contains { $0.name == copy })
        #expect(library.problems.first?.kind == .trashFailed)
        #expect(library.problems.first?.message == "no Trash here")
    }

    @Test func aTrashedThemeLeavesTheListAndBuiltInsStay() throws {
        let library = try library()
        let copy = try #require(library.duplicate("Paper"))
        #expect(library.moveToTrash(copy))
        #expect(!library.themes.contains { $0.name == copy })
        #expect(!library.moveToTrash("Paper"))
        #expect(library.themes.count == ThemeFile.builtIn.count)
    }

    @Test func aBrokenFileKeepsItsLastGoodCopyAndColorEditsLeaveItAlone() async throws {
        let library = try library()
        try "{ half".write(to: themes.appending(path: "Paper.json"), atomically: true, encoding: .utf8)
        library.reload()
        #expect(library.isUnreadable("Paper"))
        #expect(library.file(named: "Paper").colors == ThemeFile.paper.colors)
        library.setColor(pink, for: .accent, in: "Paper")
        await library.finishSaving()
        #expect(try String(contentsOf: themes.appending(path: "Paper.json"), encoding: .utf8) == "{ half")

        #expect(library.restoreBuiltIn("Paper"))
        #expect(library.problems.isEmpty)
    }

    @Test func aThemeThatIsGoneFallsBackToParabolic() throws {
        #expect(try library().file(named: "Nope").name == "Parabolic")
    }
}
