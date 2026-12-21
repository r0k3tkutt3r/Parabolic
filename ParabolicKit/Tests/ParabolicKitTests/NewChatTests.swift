import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct NewChatPicksTests {
    private let app = URL(filePath: "/work/app", directoryHint: .isDirectory)
    private let site = URL(filePath: "/work/site", directoryHint: .isDirectory)
    private let store = DraftStore()
    private let pane = UUID()

    private var box: DraftBox { store.box(for: .newChat(pane: pane)) }

    @Test func thePickedProjectSurvivesSwitchingAway() {
        box.picks.settle(fallbacks: [site], hasDraft: false) { _ in true }
        box.picks.choose(app)
        box.picks.harness = .claude
        box.picks.model = "opus"
        box.picks.mode = .plan
        let selected = box.picks
        box.text = "fix the bug"
        store.follow([.init(id: pane, content: .newChat(folder: nil))],
                     to: [.init(id: pane, content: .agent(AgentID()))])
        store.follow([.init(id: pane, content: .agent(AgentID()))],
                     to: [.init(id: pane, content: .newChat(folder: nil))])
        box.picks.settle(fallbacks: [site], hasDraft: box.hasInput) { _ in true }
        #expect(box.picks == selected)
        #expect(box.text == "fix the bug")
    }

    @Test func aPreselectedProjectStaysWhenTheFallbacksChange() {
        box.picks.settle(fallbacks: [app], hasDraft: false) { _ in true }
        box.text = "typed"
        box.picks.settle(fallbacks: [site], hasDraft: true) { _ in true }
        #expect(box.picks.folder == app)
    }

    @Test func aRemovedProjectClearsThePickAndNothingStandsIn() {
        box.picks.choose(app)
        box.text = "typed"
        box.picks.settle(fallbacks: [site], hasDraft: true) { $0 != app }
        #expect(box.picks.folder == nil)
        #expect(box.picks.lostFolder == app)
        box.picks.settle(fallbacks: [site], hasDraft: true) { $0 != app }
        #expect(box.picks.folder == nil, "nor on the next look")
        box.picks.choose(site)
        #expect(box.picks.folder == site)
        #expect(box.picks.lostFolder == nil)
    }

    @Test func aFallbackDoesNotChooseAProjectForAnExistingDraft() {
        box.text = "typed before choosing a project"
        box.picks.settle(fallbacks: [site], hasDraft: box.hasInput) { _ in true }
        #expect(box.picks.folder == nil)
    }

    @Test func withNothingTypedARemovedProjectGivesWayToTheNext() {
        box.picks.choose(app)
        box.picks.settle(fallbacks: [app, nil, site], hasDraft: false) { $0 != app }
        #expect(box.picks.folder == site)
        #expect(box.picks.lostFolder == nil)
    }

    @Test func askingForANewChatInAProjectPicksIt() {
        box.picks.choose(app)
        let agent = PaneLayout.Pane(id: pane, content: .agent(AgentID()))
        store.follow([agent], to: [.init(id: pane, content: .newChat(folder: site))])
        #expect(box.picks.folder == site)
    }

    @Test func aLayoutChangeElsewhereLeavesThePick() {
        let asked = PaneLayout.Pane(id: pane, content: .newChat(folder: site))
        store.follow([], to: [asked])
        box.picks.choose(app)
        store.follow([asked], to: [asked, .init(content: .agent(AgentID()))])
        #expect(box.picks.folder == app)
    }

    @Test func closingThePaneDropsItsPicks() {
        box.picks.choose(app)
        store.follow([.init(id: pane, content: .newChat(folder: nil))], to: [.init(content: .newChat(folder: nil))])
        #expect(box.picks.folder == nil)
    }

    @Test func switchingHarnessDropsTheChoicesThatBelongedToTheOldOne() {
        box.picks.choose(app)
        box.picks.model = "opus"
        box.picks.effort = "high"
        box.picks.fastMode = true
        box.picks.mode = .plan
        box.picks.switchHarness(to: .codex)
        #expect(box.picks.harness == .codex)
        #expect(box.picks.model == nil)
        #expect(box.picks.effort == nil)
        #expect(!box.picks.fastMode)
        #expect(box.picks.mode == nil)
        #expect(box.picks.folder == app)
    }
}

@Suite struct NewChatReadinessTests {
    private let app = URL(filePath: "/work/app", directoryHint: .isDirectory)

    private func readiness(folder: URL? = URL(filePath: "/work/app"), lost: URL? = nil,
                           models: ModelAvailability = .ready, model: String = "opus") -> NewChatReadiness {
        NewChatReadiness(folder: folder, lostFolder: lost, harness: .claude, models: models, model: model)
    }

    @Test func nothingBlocksWithAProjectAndAModel() {
        #expect(readiness().blocker == nil)
    }

    @Test func aMissingProjectBlocksAheadOfTheModels() {
        #expect(readiness(folder: nil).blocker == .noFolder)
        #expect(readiness(folder: nil, lost: app).blocker == .missingFolder(app))
        #expect(readiness(folder: nil, models: .unavailable(.cliNotFound)).blocker == .noFolder)
    }

    @Test func aModelProblemIsReportedWhileTheProjectIsStillMissing() {
        let both = readiness(folder: nil, models: .unavailable(.cliNotFound))
        #expect(both.modelBlocker == .modelsUnavailable(.claude, .cliNotFound))
    }

    @Test func aLoadingListBlocksOnlyWhenNoModelIsKnownYet() {
        #expect(readiness(models: .loading, model: "").blocker == .loadingModels(.claude))
        #expect(readiness(models: .loading, model: "gpt-9").blocker == nil, "a saved default can be sent to")
    }

    @Test func anUnavailableHarnessBlocksEvenWithASavedModel() {
        #expect(readiness(models: .unavailable(.empty)).blocker == .modelsUnavailable(.claude, .empty))
    }

    @Test func theReasonNamesWhatToDo() {
        #expect(NewChatBlocker.noFolder.reason == "Choose a project to start.")
        #expect(NewChatBlocker.missingFolder(app).reason == "“app” isn’t there anymore. Choose another project.")
        #expect(NewChatBlocker.loadingModels(.codex).reason == "Loading Codex models…")
        #expect(NewChatBlocker.modelsUnavailable(.codex, .cliNotFound).reason.contains("codex command"))
        #expect(NewChatBlocker.modelsUnavailable(.codex, .failed("boom")).reason.contains("boom"))
    }
}

@MainActor @Suite struct ModelCatalogTests {
    private let gpt = ModelOption(id: "gpt", displayName: "GPT", isDefault: true)

    /// A harness whose answer the test releases.
    @MainActor private final class Answers {
        var calls = 0
        private var waiting: CheckedContinuation<[ModelOption], any Error>?

        func next() async throws -> [ModelOption] {
            calls += 1
            return try await withCheckedThrowingContinuation { waiting = $0 }
        }

        func give(_ result: Result<[ModelOption], any Error>) async {
            while waiting == nil { await Task.yield() }
            waiting?.resume(with: result)
            waiting = nil
        }
    }

    private struct Broken: Error, CustomStringConvertible { let description = "boom" }

    private func catalog(_ answers: Answers) -> ModelCatalog {
        ModelCatalog { _ in try await answers.next() }
    }

    /// Lets the catalog's load finish once its harness has answered.
    private func settled(_ catalog: ModelCatalog, _ kind: HarnessKind, _ expected: ModelAvailability) async {
        for _ in 0..<1000 where catalog.availability(for: kind) != expected { await Task.yield() }
        #expect(catalog.availability(for: kind) == expected)
    }

    @Test func aDelayedListIsLoadingUntilItArrives() async {
        let answers = Answers()
        let catalog = catalog(answers)
        #expect(catalog.availability(for: .codex) == .loading)
        await answers.give(.success([gpt]))
        await settled(catalog, .codex, .ready)
        #expect(catalog.options(for: .codex) == [gpt])
    }

    @Test func anEmptyListIsUnavailableUntilReloadedAndIsNotAskedForAgainByItself() async {
        let answers = Answers()
        let catalog = catalog(answers)
        let draft = DraftBox()
        draft.picks.choose(URL(filePath: "/work/app"))
        draft.picks.harness = .codex
        draft.text = "keep my draft"

        func blocker() -> NewChatBlocker? {
            NewChatReadiness(folder: draft.picks.folder, lostFolder: draft.picks.lostFolder,
                             harness: .codex, models: catalog.availability(for: .codex),
                             model: catalog.options(for: .codex).first?.id ?? "").blocker
        }

        #expect(blocker() == .loadingModels(.codex))
        await answers.give(.success([]))
        await settled(catalog, .codex, .unavailable(.empty))
        #expect(blocker() == .modelsUnavailable(.codex, .empty))
        _ = catalog.options(for: .codex)
        await Task.yield()
        #expect(answers.calls == 1)

        catalog.reload(.codex)
        #expect(catalog.availability(for: .codex) == .loading)
        await answers.give(.success([gpt]))
        await settled(catalog, .codex, .ready)
        #expect(blocker() == nil)
        #expect(draft.text == "keep my draft")
    }

    @Test func aFailureSaysWhy() async {
        let answers = Answers()
        let catalog = catalog(answers)
        _ = catalog.availability(for: .codex)
        await answers.give(.failure(Broken()))
        await settled(catalog, .codex, .unavailable(.failed("boom")))
    }

    @Test func aMissingCLIBlocksClaudeThoughItHasStandIns() async {
        let answers = Answers()
        let catalog = catalog(answers)
        #expect(catalog.availability(for: .claude) == .ready, "the aliases serve until the list arrives")
        await answers.give(.failure(ClaudeHarness.Failure.cliNotFound))
        await settled(catalog, .claude, .unavailable(.cliNotFound))
    }

    @Test func claudesAliasesServeWhenItsListCannotBeRead() async {
        let answers = Answers()
        let catalog = catalog(answers)
        _ = catalog.availability(for: .claude)
        await answers.give(.failure(Broken()))
        await Task.yield()
        #expect(catalog.availability(for: .claude) == .ready)
        #expect(!catalog.options(for: .claude).isEmpty)
    }
}
