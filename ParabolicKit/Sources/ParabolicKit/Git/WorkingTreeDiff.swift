import Foundation

/// What has changed in a folder since its repository's last commit, from read-only `git` calls.
public struct WorkingTreeDiff: Equatable, Sendable {
    public struct Line: Identifiable, Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case file, header, hunk, added, removed, context }
        public let id: Int
        public let kind: Kind
        public let text: String
    }

    public let lines: [Line]
    /// New files git doesn't track yet, relative to the folder.
    public let untracked: [String]
    public var isEmpty: Bool { lines.isEmpty && untracked.isEmpty }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// The tree of a repository with no commits yet.
    private static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    public static func load(folder: URL) async throws -> WorkingTreeDiff {
        // Outside a repository `git diff` compares files instead of failing.
        _ = try await git(["rev-parse", "--git-dir"], in: folder)
        let hasCommits = (try? await git(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder)) != nil
        let diff = try await git(["diff", "--no-color", "--no-ext-diff", "--relative", hasCommits ? "HEAD" : emptyTree], in: folder)
        let untracked = try await git(["-c", "core.quotePath=false", "ls-files", "--others", "--exclude-standard"], in: folder)
        return WorkingTreeDiff(lines: parse(diff), untracked: untracked)
    }

    static func parse(_ diff: [String]) -> [Line] {
        // `---` and `+++` name the files in a header, and are changed lines inside a hunk.
        var inHunk = false
        return diff.enumerated().map { index, text in
            let kind: Line.Kind
            if text.hasPrefix("diff --git ") {
                inHunk = false
                kind = .file
            } else if text.hasPrefix("@@") {
                inHunk = true
                kind = .hunk
            } else if !inHunk {
                kind = .header
            } else {
                kind = switch text.first {
                case "+": .added
                case "-": .removed
                default: .context
                }
            }
            return Line(id: index, kind: kind, text: text)
        }
    }

    private static func git(_ arguments: [String], in folder: URL) async throws -> [String] {
        guard let executable = LoginEnvironment.which("git") else { throw Failure(description: "Couldn't find git.") }
        // Even `git diff` writes to the index to refresh it, unless told not to take locks.
        let environment = LoginEnvironment.variables.merging(["GIT_OPTIONAL_LOCKS": "0", "GIT_PAGER": "cat"]) { $1 }
        let child = try ChildProcess.spawn(executable: executable, arguments: arguments, environment: environment, directory: folder)
        try? child.stdin.close()
        var lines: [String] = []
        let exit = await child.readUntilExit { lines.append($0) }
        guard exit.status == 0 else {
            let reason = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(description: reason.isEmpty ? "git \(arguments[0]) failed." : reason)
        }
        return lines
    }
}
