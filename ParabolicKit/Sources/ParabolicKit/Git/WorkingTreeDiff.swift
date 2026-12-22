import Foundation

/// One changed file in one area of the working tree.
public struct FileDiff: Identifiable, Hashable, Sendable {
    public enum Area: String, CaseIterable, Hashable, Sendable {
        /// In the index, waiting for the next commit.
        case staged
        /// Changed in the folder since it was staged or committed.
        case unstaged
        /// New files git doesn't track yet.
        case untracked
    }

    public enum Change: Hashable, Sendable {
        case added, modified, deleted, typeChanged, conflicted, untracked
        case renamed(from: String)
        case copied(from: String)
    }

    public enum Body: Hashable, Sendable {
        case hunks([Hunk])
        case binary
        /// An untracked file too big to read whole.
        case tooLarge
    }

    public let area: Area
    /// Relative to the folder.
    public let path: String
    public let change: Change
    public let body: Body
    /// `100644 → 100755` when the mode changed.
    public let modeChange: String?

    public var id: String { "\(area.rawValue):\(path)" }

    /// nil when there are no lines to count.
    public var additions: Int? { count(.added) }
    public var deletions: Int? { count(.removed) }

    private func count(_ kind: DiffLine.Kind) -> Int? {
        guard case .hunks(let hunks) = body else { return nil }
        return hunks.reduce(0) { $0 + $1.lines.count { $0.kind == kind } }
    }
}

/// What has changed in a folder since its repository's last commit, from read-only `git` calls.
public struct WorkingTreeDiff: Equatable, Sendable {
    /// Staged files first, then unstaged, then untracked, each in path order.
    public let files: [FileDiff]
    /// Where the files are: the branch, and the worktree when the folder is a linked one. nil when git
    /// wouldn't say.
    public internal(set) var checkout: Checkout?
    public var isEmpty: Bool { files.isEmpty }

    public func files(in area: FileDiff.Area) -> [FileDiff] { files.filter { $0.area == area } }

    /// The entry to show for a path an agent edited. The edit is in the folder and not yet staged, so
    /// that area comes first.
    public func file(at path: String) -> FileDiff? {
        [FileDiff.Area.unstaged, .untracked, .staged].lazy
            .compactMap { area in files.first { $0.area == area && $0.path == path } }.first
    }

    /// Why the changes can't be listed.
    public enum Failure: Error, Equatable, Sendable {
        /// The folder is gone, or isn't one this app is allowed to read.
        case unreadable
        case notRepository
        /// Git ran and failed, with what it said.
        case git(String)
    }

    /// Bigger untracked files show as a name only.
    static let untrackedLimit = 1 << 20

    public static func load(folder: URL) async throws -> WorkingTreeDiff {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
              FileManager.default.isReadableFile(atPath: folder.path),
              FileManager.default.isExecutableFile(atPath: folder.path) else { throw Failure.unreadable }
        // Status names paths from the repository's top; diffs, with --relative, from the folder.
        let prefix: String
        do {
            prefix = try await git(["rev-parse", "--show-prefix"], in: folder).first ?? ""
        } catch Failure.git(let reason) where reason.localizedCaseInsensitiveContains("not a git repository") {
            throw Failure.notRepository
        }
        async let checkout = Checkout.load(folder: folder)
        async let status = git(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--", "."], in: folder)
        async let staged = git(diffArguments + ["--cached"], in: folder)
        async let unstaged = git(diffArguments, in: folder)
        let entries = GitStatus.parse(try await status.joined(separator: "\n"), prefix: prefix)
        let patches: [FileDiff.Area: [FilePatch]] = [
            .staged: UnifiedDiff.parse(try await staged.joined(separator: "\n")),
            .unstaged: UnifiedDiff.parse(try await unstaged.joined(separator: "\n")),
        ]
        var diff = WorkingTreeDiff(entries: entries, patches: patches) { path in
            readUntracked(folder.appending(path: path))
        }
        diff.checkout = await checkout
        return diff
    }

    /// Where the repository keeps its index and refs, which a commit or `git add` changes without
    /// touching the folder when the folder is below the repository's top.
    public static func gitDirectory(of folder: URL) async -> URL? {
        (try? await git(["rev-parse", "--absolute-git-dir"], in: folder).first).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Whether changes at these paths can change the diff: all can but those to files git ignores, as
    /// a build writes. A `.gitignore` and anything of the repository's own (index, HEAD, refs) always
    /// can, and so does whatever git can't answer for.
    public static func isAffected(byChangesAt paths: [String], in folder: URL, gitDirectory: URL?) async -> Bool {
        // FSEvents names files by their real paths.
        func real(_ url: URL) -> String {
            guard let resolved = realpath(url.path, nil) else { return url.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let root = real(folder) + "/", repository = gitDirectory.map { real($0) + "/" }
        var files: Set<String> = []
        for path in paths {
            if let repository, path.hasPrefix(repository) { return true }
            guard path.hasPrefix(root) else { return true }
            let file = String(path.dropFirst(root.count))
            let components = file.split(separator: "/")
            if components.isEmpty || components.contains(".git") || components.last == ".gitignore" { return true }
            files.insert(file)
        }
        var rest = Array(files)[...]
        while !rest.isEmpty {
            let asked = rest.prefix(500)
            rest = rest.dropFirst(asked.count)
            // A line for each ignored one; tracked files never count as ignored.
            guard let ignored = try? await git(["check-ignore", "--"] + asked, in: folder),
                  ignored.count(where: { !$0.isEmpty }) == asked.count else { return true }
        }
        return false
    }

    private static let diffArguments = ["-c", "core.quotePath=false", "diff", "-M", "--relative",
                                        "--no-color", "--no-ext-diff", "--submodule=short"]

    /// Joins status entries to their patches. Status decides which files are listed and how they
    /// changed; a patch supplies the lines.
    init(entries: [GitStatus.Entry], patches: [FileDiff.Area: [FilePatch]], untracked: (String) -> FileDiff.Body) {
        var byPath: [FileDiff.Area: [String: FilePatch]] = [:]
        for (area, list) in patches {
            byPath[area] = Dictionary(list.map { ($0.path, $0) }) { first, _ in first }
        }
        var files: [FileDiff] = []
        for area in FileDiff.Area.allCases {
            for entry in entries {
                guard let change = entry.change(in: area) else { continue }
                if area == .untracked {
                    files.append(FileDiff(area: area, path: entry.path, change: change, body: untracked(entry.path), modeChange: nil))
                    continue
                }
                let patch = byPath[area]?[entry.path]
                let modes = patch.flatMap { patch in
                    patch.oldMode.flatMap { old in patch.newMode.map { "\(old) → \($0)" } }
                }
                files.append(FileDiff(area: area, path: entry.path, change: change,
                                      body: patch?.body ?? .hunks([]), modeChange: modes))
            }
        }
        self.files = files
    }

    /// An untracked file as one hunk of added lines.
    static func readUntracked(_ url: URL) -> FileDiff.Body {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= untrackedLimit else { return .tooLarge }
        guard let data = try? Data(contentsOf: url) else { return .hunks([]) }
        // Git's own test: a NUL in the first 8000 bytes.
        if data.prefix(8000).contains(0) { return .binary }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return .hunks([]) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let endsInNewline = lines.last == ""
        if endsInNewline { lines.removeLast() }
        var rows = lines.enumerated().map { DiffLine(kind: .added, text: $1, oldNumber: nil, newNumber: $0 + 1) }
        if !endsInNewline { rows.append(DiffLine(kind: .noNewlineAtEnd, text: "No newline at end of file", oldNumber: nil, newNumber: nil)) }
        return .hunks([Hunk(header: "@@ -0,0 +1,\(lines.count) @@", lines: rows)])
    }

    static func git(_ arguments: [String], in folder: URL) async throws -> [String] {
        guard let executable = LoginEnvironment.which("git") else { throw Failure.git("Couldn't find git.") }
        // Even `git status` writes to the index to refresh it, unless told not to take locks; a
        // write would wake the folder watch and reload again. Messages stay English, to tell a folder
        // without a repository from other failures; an empty LC_ALL lets LC_MESSAGES say so.
        let environment = LoginEnvironment.variables.merging(["GIT_OPTIONAL_LOCKS": "0", "GIT_PAGER": "cat",
                                                              "LC_ALL": "", "LC_MESSAGES": "C"]) { $1 }
        let child = try ChildProcess.spawn(executable: executable, arguments: arguments, environment: environment, directory: folder)
        try? child.stdin.close()
        var lines: [String] = []
        let exit = await child.readUntilExit { lines.append($0) }
        guard exit.status == 0 else {
            let reason = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.git(reason.isEmpty ? "git \(arguments.first { !$0.hasPrefix("-") && !$0.contains("=") } ?? "") failed." : reason)
        }
        return lines
    }
}

/// `git status --porcelain=v2 -z`, which names each file's staged and unstaged state.
enum GitStatus {
    struct Entry: Hashable {
        /// Relative to the folder.
        let path: String
        /// The status letters: index, then worktree. `.` is unchanged; `?` untracked.
        let index: Character
        let worktree: Character
        let original: String?
        /// A merge conflict, whatever its letters say.
        var isConflict = false

        func change(in area: FileDiff.Area) -> FileDiff.Change? {
            if index == "?" { return area == .untracked ? .untracked : nil }
            if isConflict { return area == .unstaged ? .conflicted : nil }
            switch area {
            case .staged: return Self.change(index, original: original)
            case .unstaged: return Self.change(worktree, original: nil)
            case .untracked: return nil
            }
        }

        private static func change(_ letter: Character, original: String?) -> FileDiff.Change? {
            switch letter {
            case "M": .modified
            case "A": .added
            case "D": .deleted
            case "T": .typeChanged
            case "R": .renamed(from: original ?? "")
            case "C": .copied(from: original ?? "")
            default: nil
            }
        }
    }

    static func parse(_ output: String, prefix: String) -> [Entry] {
        func relative(_ path: String) -> String {
            path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        }
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var entries: [Entry] = []
        while let field = fields.popFirst() {
            let parts = field.split(separator: " ", omittingEmptySubsequences: false)
            guard let type = parts.first else { continue }
            switch type {
            case "1", "2", "u":
                // Space-separated fields before the path: 8 for ordinary, 9 for renames, 10 for conflicts.
                let before = type == "1" ? 8 : type == "2" ? 9 : 10
                guard parts.count > before, parts[1].count == 2 else { continue }
                let path = parts[before...].joined(separator: " ")
                let original = type == "2" ? fields.popFirst().map(relative) : nil
                let letters = Array(parts[1])
                entries.append(Entry(path: relative(path), index: letters[0], worktree: letters[1],
                                     original: original, isConflict: type == "u"))
            case "?":
                entries.append(Entry(path: relative(String(field.dropFirst(2))), index: "?", worktree: "?", original: nil))
            default:
                continue
            }
        }
        return entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
