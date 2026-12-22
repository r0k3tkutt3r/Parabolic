import Foundation
import Testing
@testable import ParabolicKit

private enum GitFixture {
    static let dir = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../Fixtures/git").standardized

    static func text(_ name: String) throws -> String {
        try String(contentsOf: dir.appending(path: name), encoding: .utf8)
    }

    static func patches(_ name: String) throws -> [String: FilePatch] {
        Dictionary(uniqueKeysWithValues: try UnifiedDiff.parse(text(name)).map { ($0.path, $0) })
    }
}

private func lines(_ body: FileDiff.Body) -> [DiffLine] {
    guard case .hunks(let hunks) = body else { return [] }
    return hunks.flatMap(\.lines)
}

@Suite struct UnifiedDiffTests {
    @Test func aRenameKeepsBothPathsAndNumbersLinesFromItsHunk() throws {
        let patch = try #require(try GitFixture.patches("staged.diff")["src/renamed.txt"])
        #expect(patch.oldPath == "src/moved.txt")
        let rows = lines(patch.body)
        #expect(rows.map(\.kind) == [.context, .context, .context, .removed, .added])
        #expect(rows.first?.oldNumber == 7 && rows.first?.newNumber == 7)
        #expect(rows[3].text == "ten" && rows[3].oldNumber == 10 && rows[3].newNumber == nil)
        #expect(rows[4].text == "TEN" && rows[4].oldNumber == nil && rows[4].newNumber == 10)
    }

    @Test func aBinaryFileHasNoLines() throws {
        let patch = try #require(try GitFixture.patches("staged.diff")["image.bin"])
        #expect(patch.body == .binary)
    }

    @Test func theNoNewlineMarkerIsItsOwnUnnumberedRow() throws {
        let patch = try #require(try GitFixture.patches("staged.diff")["no-newline.txt"])
        let rows = lines(patch.body)
        #expect(rows.map(\.kind) == [.context, .context, .added, .noNewlineAtEnd])
        #expect(rows[2].text == "gamma" && rows[2].newNumber == 3)
        #expect(rows[3].oldNumber == nil && rows[3].newNumber == nil)
    }

    @Test func newAndDeletedFilesHaveOneSide() throws {
        let patches = try GitFixture.patches("staged.diff")
        #expect(patches["added.txt"]?.oldPath == nil)
        #expect(lines(patches["added.txt"]!.body).map(\.text) == ["brand", "new"])
        #expect(patches["deleted.txt"]?.newPath == nil)
        #expect(lines(patches["deleted.txt"]!.body).map(\.kind) == [.removed])
    }

    @Test func aModeChangeAloneHasModesAndNoHunks() throws {
        let patch = try #require(try GitFixture.patches("staged.diff")["script.sh"])
        #expect(patch.oldMode == "100644" && patch.newMode == "100755")
        #expect(patch.body == .hunks([]))
    }

    @Test func aPathWithSpacesLosesGitsTrailingTab() throws {
        let patches = try GitFixture.patches("unstaged.diff")
        #expect(Set(patches.keys) == ["both.txt", "name with spaces.txt"])
        #expect(lines(patches["name with spaces.txt"]!.body).map(\.text) == ["keep", "more"])
    }

    @Test func aConflictReadsAsACombinedDiff() throws {
        let patch = try #require(try GitFixture.patches("conflict.diff")["clash.txt"])
        let rows = lines(patch.body)
        #expect(rows.map(\.text) == ["shared", "<<<<<<< HEAD", "ours", "=======", "theirs", ">>>>>>> other"])
        #expect(rows.map(\.kind) == [.context, .added, .added, .added, .added, .added])
        #expect(rows.map(\.newNumber) == [1, 2, 3, 4, 5, 6])
    }

    @Test func quotedPathsAreUnescaped() {
        #expect(UnifiedDiff.unquote(#""tab\there \"q\" caf\303\251""#) == "tab\there \"q\" café")
        let patches = UnifiedDiff.parse("""
            diff --git "a/x\\ty" "b/x\\ty"
            new file mode 100644
            --- /dev/null
            +++ "b/x\\ty"
            @@ -0,0 +1 @@
            +hi

            """)
        #expect(patches.map(\.path) == ["x\ty"])
        #expect(patches.first?.oldPath == nil)
    }
}

@Suite struct WorkingTreeDiffTests {
    private func fixtureDiff() throws -> WorkingTreeDiff {
        let entries = GitStatus.parse(try GitFixture.text("status.txt"), prefix: "")
        let patches: [FileDiff.Area: [FilePatch]] = [
            .staged: UnifiedDiff.parse(try GitFixture.text("staged.diff")),
            .unstaged: UnifiedDiff.parse(try GitFixture.text("unstaged.diff")),
        ]
        return WorkingTreeDiff(entries: entries, patches: patches) { _ in .hunks([]) }
    }

    @Test func statusSortsFilesIntoTheirAreas() throws {
        let diff = try fixtureDiff()
        #expect(diff.files(in: .staged).map(\.path) == ["added.txt", "both.txt", "deleted.txt", "image.bin",
                                                         "no-newline.txt", "script.sh", "src/renamed.txt"])
        #expect(diff.files(in: .unstaged).map(\.path) == ["both.txt", "name with spaces.txt"])
        #expect(diff.files(in: .untracked).map(\.path) == ["notes/todo.md", "untracked.txt"])
    }

    @Test func eachFileSaysHowItChangedAndCountsItsLines() throws {
        let files = Dictionary(uniqueKeysWithValues: try fixtureDiff().files.map { ($0.id, $0) })
        #expect(files["staged:src/renamed.txt"]?.change == .renamed(from: "src/moved.txt"))
        #expect(files["staged:deleted.txt"]?.change == .deleted)
        #expect(files["staged:added.txt"]?.change == .added)
        #expect(files["staged:both.txt"]?.additions == 1 && files["staged:both.txt"]?.deletions == 1)
        #expect(files["unstaged:both.txt"]?.additions == 1 && files["unstaged:both.txt"]?.deletions == 0)
        #expect(files["staged:image.bin"]?.additions == nil)
        #expect(files["staged:script.sh"]?.modeChange == "100644 → 100755")
    }

    @Test func aConflictIsListedOnceAsUnstaged() throws {
        let entries = GitStatus.parse(try GitFixture.text("conflict-status.txt"), prefix: "")
        let diff = WorkingTreeDiff(entries: entries, patches: [.unstaged: UnifiedDiff.parse(try GitFixture.text("conflict.diff"))]) { _ in .hunks([]) }
        #expect(diff.files.map(\.id) == ["unstaged:clash.txt"])
        #expect(diff.files.first?.change == .conflicted)
        #expect(diff.files.first?.additions == 5)
    }

    @Test func pathsInASubfolderAreRelativeToIt() {
        let status = "1 .M N... 100644 100644 100644 a b sub/x\0? sub/new\0"
        #expect(GitStatus.parse(status, prefix: "sub/").map(\.path) == ["new", "x"])
    }

    @Test func untrackedFilesReadAsAddedLinesOrBinary() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("one\ntwo".utf8).write(to: dir.appending(path: "text"))
        try Data([0x89, 0x50, 0x00, 0x01]).write(to: dir.appending(path: "png"))
        let text = lines(WorkingTreeDiff.readUntracked(dir.appending(path: "text")))
        #expect(text.map(\.kind) == [.added, .added, .noNewlineAtEnd])
        #expect(text.map(\.newNumber) == [1, 2, nil])
        #expect(WorkingTreeDiff.readUntracked(dir.appending(path: "png")) == .binary)
    }

    @Test func onlyChangesToIgnoredFilesLeaveTheDiffAlone() async throws {
        let repo = try temporaryRoot()
        try git(repo, "init", "-q")
        func write(_ name: String, _ text: String = "x") throws {
            let url = repo.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write(".gitignore", "build/\n*.log\n.gitignored\n")
        try write("src/tracked.log")
        try git(repo, "add", "-f", ".gitignore", "src/tracked.log")
        try write("build/deep/a b.o")
        try write("debug.log")
        try write("src/new.txt")
        let gitDirectory = await WorkingTreeDiff.gitDirectory(of: repo)
        // As FSEvents names them.
        let real = String(cString: try #require(realpath(repo.path, nil)))
        func affected(_ names: String...) async -> Bool {
            await WorkingTreeDiff.isAffected(byChangesAt: names.map { "\(real)/\($0)" }, in: repo, gitDirectory: gitDirectory)
        }

        #expect(await !affected("build/deep/a b.o", "debug.log", "build", "build/deep", "build/gone.o"))
        #expect(await affected("build/deep/a b.o", "src/new.txt"), "one that shows is enough")
        #expect(await affected("src/tracked.log"), "tracked, whatever the patterns say")
        #expect(await affected(".gitignore"))
        #expect(await affected(".git/index"))
        #expect(await affected(".git/refs/heads/main"))
        #expect(await WorkingTreeDiff.isAffected(byChangesAt: ["/elsewhere/file"], in: repo, gitDirectory: gitDirectory))
    }

    private func git(_ folder: URL, _ arguments: String...) throws {
        let git = Process()
        git.executableURL = URL(filePath: "/usr/bin/git")
        git.arguments = ["-C", folder.path, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments
        git.standardOutput = FileHandle.nullDevice
        try git.run()
        git.waitUntilExit()
    }

    /// Runs real git in a scratch repository, from a subfolder, as an agent's workspace may be.
    @Test func loadsARepositoryFromASubfolder() async throws {
        let repo = try temporaryRoot()
        let sub = repo.appending(path: "app")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try git(repo, "init", "-q")
        try Data("a\n".utf8).write(to: sub.appending(path: "kept.txt"))
        try Data("outside\n".utf8).write(to: repo.appending(path: "root.txt"))
        try git(repo, "add", "-A")
        try git(repo, "commit", "-qm", "base")
        try Data("a\nb\n".utf8).write(to: sub.appending(path: "kept.txt"))
        try Data("changed\n".utf8).write(to: repo.appending(path: "root.txt"))
        try Data("fresh\n".utf8).write(to: sub.appending(path: "new.txt"))

        let diff = try await WorkingTreeDiff.load(folder: sub)
        #expect(diff.files.map(\.id) == ["unstaged:kept.txt", "untracked:new.txt"])
        #expect(lines(diff.files[0].body).map(\.text) == ["a", "b"])
        #expect(lines(diff.files[1].body).map(\.text) == ["fresh"])
    }

    @Test func aRepositoryWithNoCommitsStagesAgainstNothing() async throws {
        let folder = try temporaryRoot()
        try git(folder, "init", "-q")
        let file = folder.appending(path: "a.txt")
        try "one\n-- two\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await WorkingTreeDiff.load(folder: folder).files.map(\.id) == ["untracked:a.txt"])
        try git(folder, "add", ".")
        #expect(try await WorkingTreeDiff.load(folder: folder).files.map { "\($0.id) +\($0.additions ?? -1)" } == ["staged:a.txt +2"])
        try git(folder, "commit", "-qm", "first")
        #expect(try await WorkingTreeDiff.load(folder: folder).isEmpty)

        try "one\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        let rows = lines(try await WorkingTreeDiff.load(folder: folder).files[0].body)
        #expect(rows.filter { $0.kind == .removed }.map(\.text) == ["-- two"], "a removed line that looks like a header")
        #expect(rows.filter { $0.kind == .added }.map(\.text) == ["three"])
    }

    @Test func aFolderOutsideAnyRepositorySaysSo() async throws {
        let folder = try temporaryRoot()
        await #expect(throws: WorkingTreeDiff.Failure.notRepository) { try await WorkingTreeDiff.load(folder: folder) }
    }

    @Test func aMissingFolderOrAFileIsUnreadableNotAGitProblem() async throws {
        let folder = try temporaryRoot()
        let file = folder.appending(path: "a.txt")
        try Data("a".utf8).write(to: file)
        for bad in [folder.appending(path: "gone"), file] {
            await #expect(throws: WorkingTreeDiff.Failure.unreadable) { try await WorkingTreeDiff.load(folder: bad) }
        }
    }

    @Test func aFolderWithoutReadPermissionIsUnreadable() async throws {
        let folder = try temporaryRoot().appending(path: "locked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        await #expect(throws: WorkingTreeDiff.Failure.unreadable) { try await WorkingTreeDiff.load(folder: folder) }
    }

    @Test func theDiffSaysWhichBranchAndLinkedWorktreeItIsFrom() async throws {
        let root = try temporaryRoot()
        let repo = root.appending(path: "repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        #expect(try await WorkingTreeDiff.load(folder: repo).checkout == Checkout(branch: "main"), "before any commit")
        try Data("a".utf8).write(to: repo.appending(path: "a.txt"))
        try git(repo, "add", "-A")
        try git(repo, "commit", "-qm", "base")
        try git(repo, "worktree", "add", "-q", "-b", "side", root.appending(path: "side-tree").path)
        #expect(try await WorkingTreeDiff.load(folder: repo).checkout == Checkout(branch: "main"))
        #expect(try await WorkingTreeDiff.load(folder: root.appending(path: "side-tree")).checkout
                == Checkout(branch: "side", worktree: "side-tree"))

        try git(repo, "checkout", "-q", "--detach")
        let detached = try await WorkingTreeDiff.load(folder: repo).checkout
        #expect(detached?.branch == nil && detached?.detachedAt?.isEmpty == false)
    }
}

@Suite struct FolderWatchTests {
    @Test func aWriteUnderTheFolderIsReported() async throws {
        let root = try temporaryRoot()
        let folder = URL(filePath: String(cString: try #require(realpath(root.path, nil))), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "deep/er"), withIntermediateDirectories: true)
        let changes = FolderWatch.changes(under: [folder], latency: .milliseconds(50))
        // FSEvents starts a moment after the stream is created.
        try await Task.sleep(for: .milliseconds(300))
        try Data("x".utf8).write(to: folder.appending(path: "deep/er/file.txt"))
        let reported = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await paths in changes where paths.contains(folder.appending(path: "deep/er/file.txt").path) { return true }
                return false
            }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            let first = await group.next()!
            group.cancelAll()
            return first
        }
        #expect(reported)
    }
}
