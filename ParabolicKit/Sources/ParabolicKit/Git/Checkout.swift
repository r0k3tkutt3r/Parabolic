import Foundation

/// Which branch and worktree a folder's changes belong to.
public struct Checkout: Equatable, Sendable {
    /// nil when HEAD is detached.
    public let branch: String?
    /// The short commit a detached HEAD is at.
    public let detachedAt: String?
    /// The folder name of the linked worktree this is; nil for the repository's own checkout.
    public let worktree: String?

    public init(branch: String?, detachedAt: String? = nil, worktree: String? = nil) {
        self.branch = branch; self.detachedAt = detachedAt; self.worktree = worktree
    }

    /// nil when the folder isn't in a work tree git can name, which just leaves the cue out.
    static func load(folder: URL) async -> Checkout? {
        guard let ids = try? await WorkingTreeDiff.git(["rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel"], in: folder),
              ids.count == 3 else { return nil }
        func resolved(_ path: String) -> String {
            (path.hasPrefix("/") ? URL(filePath: path) : folder.appending(path: path)).standardizedFileURL.resolvingSymlinksInPath().path
        }
        let isLinked = resolved(ids[0]) != resolved(ids[1])
        let worktree = isLinked ? URL(filePath: ids[2]).lastPathComponent : nil
        if let branch = try? await WorkingTreeDiff.git(["branch", "--show-current"], in: folder).first, !branch.isEmpty {
            return Checkout(branch: branch, worktree: worktree)
        }
        let commit = try? await WorkingTreeDiff.git(["rev-parse", "--short", "HEAD"], in: folder).first
        return Checkout(branch: nil, detachedAt: commit, worktree: worktree)
    }
}

/// What the review surface says it shows, in words: so a reader knows the folder, the branch or
/// worktree, and who else may have written to it. It never says who wrote a change, because a path
/// in the diff doesn't tell.
public struct ReviewScope: Equatable, Sendable {
    public static let title = "All uncommitted changes"

    public let folderName: String
    public let checkout: Checkout?
    /// Agents whose folder this is, running or not.
    public let agents: Int

    public init(folderName: String, checkout: Checkout?, agents: Int) {
        self.folderName = folderName; self.checkout = checkout; self.agents = agents
    }

    /// `Parabolic · branch main`, or for a linked worktree `worktree ui-diff · branch ui-diff`.
    public var location: String {
        var parts: [String] = []
        if let worktree = checkout?.worktree {
            if worktree != folderName { parts.append(folderName) }
            parts.append("worktree \(worktree)")
        } else {
            parts.append(folderName)
        }
        if let branch = checkout?.branch {
            parts.append("branch \(branch)")
        } else if let commit = checkout?.detachedAt {
            parts.append("detached at \(commit)")
        }
        return parts.joined(separator: " · ")
    }

    /// Set when more than one agent works here: their edits and anyone else's are all in the list.
    public var sharing: String? { agents > 1 ? "\(agents) agents share this folder" : nil }
}

extension AgentStore {
    /// The agents whose folder is this one.
    public func agentCount(in folder: URL) -> Int {
        // Paths, not URLs: a folder and the same folder with a trailing slash are one.
        let target = folder.standardizedFileURL.path
        return sessions.count { $0.folder.standardizedFileURL.path == target }
    }
}
