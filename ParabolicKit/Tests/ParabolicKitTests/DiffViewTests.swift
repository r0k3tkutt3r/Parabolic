import Foundation
import Testing
@testable import ParabolicKit

private func file(_ path: String, hunks: Int = 1, area: FileDiff.Area = .unstaged) -> FileDiff {
    let body = (0..<hunks).map { Hunk(header: "@@ \($0) @@", lines: []) }
    return FileDiff(area: area, path: path, change: .modified, body: .hunks(body), modeChange: nil)
}

private func diff(_ paths: String...) -> WorkingTreeDiff {
    WorkingTreeDiff(entries: paths.map { GitStatus.Entry(path: $0, index: ".", worktree: "M", original: nil) },
                    patches: [:]) { _ in .hunks([]) }
}

private func loaded(_ outcome: Result<WorkingTreeDiff, any Error>) -> DiffLoadState {
    var state = DiffLoadState()
    state.began()
    state.finished(outcome)
    return state
}

@Suite struct DiffLoadStateTests {
    @Test func aQuickFirstLoadShowsNoLoadingState() {
        var state = DiffLoadState()
        state.began()
        #expect(state.screen == .blank)
        state.finished(.success(diff()))
        #expect(state.screen == .empty)
    }

    @Test func aSlowFirstLoadSaysItIsLoading() {
        var state = DiffLoadState()
        state.began()
        state.slowed(load: 1)
        #expect(state.screen == .loading)
        #expect(!state.isRefreshing, "there is nothing to refresh yet")
        state.finished(.success(diff("a")))
        #expect(state.screen == .files(diff("a")))
    }

    @Test func aSlowRefreshKeepsTheResultAndMarksItBusy() {
        var state = loaded(.success(diff("a")))
        state.began()
        #expect(!state.isRefreshing)
        state.slowed(load: 2)
        #expect(state.screen == .files(diff("a")))
        #expect(state.isRefreshing)
        state.finished(.success(diff("a")))
        #expect(!state.isRefreshing)
    }

    @Test func aTimerFromAnEarlierLoadSaysNothing() {
        var state = loaded(.success(diff("a")))
        state.began()
        state.slowed(load: 1)
        #expect(!state.isRefreshing)
    }

    @Test func failuresAreToldApartAndARetryCanSucceed() {
        var state = loaded(.failure(WorkingTreeDiff.Failure.notRepository))
        #expect(state.screen == .failed(.notRepository))
        state.began()
        state.finished(.failure(WorkingTreeDiff.Failure.unreadable))
        #expect(state.screen == .failed(.unreadable))
        state.began()
        state.finished(.success(diff()))
        #expect(state.screen == .empty)
    }

    @Test func onlyGitsOwnFailureHasDetail() {
        #expect(WorkingTreeDiff.Failure.git("fatal: bad object").detail == "fatal: bad object")
        #expect(WorkingTreeDiff.Failure.notRepository.detail == nil)
        #expect(WorkingTreeDiff.Failure.unreadable.detail == nil)
    }
}

@Suite struct DiffRevealTests {
    private func reveal(_ path: String) -> ChangeReveal {
        ChangeReveal(folder: URL(filePath: "/p"), path: path, serial: UUID())
    }

    @Test func aFileThatIsThereShowsAtOnceEveryTimeItIsAsked() {
        let state = loaded(.success(diff("a")))
        var request = DiffReveal()
        for _ in 0..<2 {
            request.ask(reveal("a"), loadsStarted: state.started)
            #expect(request.resolve(in: state) == .show(diff("a").files[0]))
            #expect(request.resolve(in: state) == nil, "answered once")
        }
    }

    @Test func aRevertedFileIsReportedAfterAFreshLoadAndNeverComesBack() {
        var state = loaded(.success(diff()))
        var request = DiffReveal()
        request.ask(reveal("a"), loadsStarted: state.started)
        #expect(request.resolve(in: state) == nil, "the result is from before the request")
        state.began()
        state.finished(.success(diff()))
        #expect(request.resolve(in: state) == .missing(path: "a"))
        state.began()
        state.finished(.success(diff("a")))
        #expect(request.resolve(in: state) == nil, "a later edit doesn't jump")
    }

    @Test func aLoadAlreadyRunningDoesNotCountAsFresh() {
        var state = DiffLoadState()
        state.began()
        var request = DiffReveal()
        request.ask(reveal("a"), loadsStarted: state.started)
        state.finished(.success(diff()))
        #expect(request.resolve(in: state) == nil)
        state.began()
        state.finished(.success(diff("a")))
        #expect(request.resolve(in: state) == .show(diff("a").files[0]))
    }

    @Test func aFailedFreshLoadRetiresTheRequest() {
        var state = DiffLoadState()
        var request = DiffReveal()
        request.ask(reveal("a"), loadsStarted: state.started)
        state.began()
        state.finished(.failure(WorkingTreeDiff.Failure.git("locked")))
        #expect(request.resolve(in: state) == nil)
        state.began()
        state.finished(.success(diff("a")))
        #expect(request.resolve(in: state) == nil)
    }

    @MainActor @Test func anAnsweredRequestIsNotReplayed() throws {
        let fakes = FakeHarnesses(FakeBehavior())
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        defer { store.shutdown() }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root)
        store.showChange(at: "a", by: agent.id)
        let first = try #require(store.revealedChange)
        store.showChange(at: "a", by: agent.id)
        store.finishReveal(first)
        #expect(store.revealedChange != nil, "the newer request stands")
        store.finishReveal(try #require(store.revealedChange))
        #expect(store.revealedChange == nil)
    }
}

@Suite struct DiffOutlineTests {
    private let outline = DiffOutline(files: [file("a", hunks: 10), file("b")])

    @Test func nextWalksTenHunksThenTheSecondFile() {
        var cursor: DiffOutline.Cursor?
        var seen: [String] = []
        while let stop = outline.next(from: cursor) {
            seen.append(stop.id)
            cursor = DiffOutline.Cursor(stop)
        }
        #expect(seen == (0..<10).map { "unstaged:a#\($0)" } + ["unstaged:b#0"])
    }

    @Test func previousWalksBackAndStopsAtTheTop() {
        var cursor = DiffOutline.Cursor(DiffOutline.Stop(file: "unstaged:b", hunk: 0))
        var seen: [String] = []
        while let stop = outline.previous(from: cursor) {
            seen.append(stop.id)
            cursor = DiffOutline.Cursor(stop)
        }
        #expect(seen == (0..<10).reversed().map { "unstaged:a#\($0)" })
    }

    @Test func previousFromInsideAHunkGoesToItsStart() {
        let inside = DiffOutline.Cursor(file: "unstaged:a", hunk: 3, atStart: false)
        #expect(outline.previous(from: inside)?.id == "unstaged:a#3")
        #expect(outline.next(from: inside)?.id == "unstaged:a#4")
    }

    @Test func aFileWithNoHunksIsOneStop() {
        let binary = FileDiff(area: .staged, path: "img", change: .added, body: .binary, modeChange: nil)
        let outline = DiffOutline(files: [binary, file("a")])
        #expect(outline.next(from: nil)?.id == "staged:img")
        #expect(outline.next(from: DiffOutline.Cursor(file: "staged:img", hunk: nil, atStart: true))?.id == "unstaged:a#0")
    }

    @Test func aPlaceStillOnScreenOutranksTheTopRow() {
        let top = DiffOutline.Cursor(file: "unstaged:a", hunk: 7, atStart: false)
        let landed = DiffOutline.Cursor(file: "unstaged:b", hunk: 0, atStart: true)
        #expect(DiffOutline.cursor(top: top, landed: landed, visible: ["unstaged:b#0"]) == landed)
        #expect(DiffOutline.cursor(top: top, landed: landed, visible: ["unstaged:a#7.2"]) == top)
        #expect(DiffOutline.cursor(top: top, landed: nil, visible: []) == top)
    }

    @Test func filesHaveAPositionAndNeighbours() {
        #expect(outline.position(of: "unstaged:b") == 2)
        #expect(outline.position(of: nil) == nil)
        #expect(outline.file(1, from: "unstaged:a") == "unstaged:b")
        #expect(outline.file(1, from: "unstaged:b") == nil)
        #expect(outline.file(-1, from: "unstaged:a") == nil)
    }
}

@Suite struct ReviewScopeTests {
    @Test func theScopeNamesTheFolderAndBranch() {
        let scope = ReviewScope(folderName: "app", checkout: Checkout(branch: "main"), agents: 1)
        #expect(scope.location == "app · branch main")
        #expect(scope.sharing == nil)
    }

    @Test func aLinkedWorktreeIsNamed() {
        let same = ReviewScope(folderName: "ui", checkout: Checkout(branch: "ui", worktree: "ui"), agents: 1)
        #expect(same.location == "worktree ui · branch ui")
        let below = ReviewScope(folderName: "app", checkout: Checkout(branch: nil, detachedAt: "abc123", worktree: "ui"), agents: 1)
        #expect(below.location == "app · worktree ui · detached at abc123")
        #expect(ReviewScope(folderName: "app", checkout: nil, agents: 0).location == "app")
    }

    @Test func sharingIsSaidOnlyForTwoOrMore() {
        #expect(ReviewScope(folderName: "app", checkout: nil, agents: 2).sharing == "2 agents share this folder")
    }

    @MainActor @Test func agentsAreCountedByFolder() throws {
        let fakes = FakeHarnesses(FakeBehavior())
        let root = try temporaryRoot()
        let folder = root.appending(path: "app", directoryHint: .isDirectory)
        let other = root.appending(path: "tree", directoryHint: .isDirectory)
        for url in [folder, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let store = AgentStore(root: root, makeHarness: fakes.make)
        defer { store.shutdown() }
        for url in [folder, folder, other] { _ = store.createAgent(harness: .claude, model: "haiku", folder: url) }
        #expect(store.agentCount(in: URL(filePath: folder.path)) == 2)
        #expect(store.agentCount(in: other) == 1)
    }
}
