import Foundation

/// The files in an agent's folder that the user can mention, as paths relative to it.
public enum FileIndex {
    public static let limit = 20_000

    /// Git's own list when the folder is in a repository, so ignored files stay out; otherwise a walk.
    @concurrent
    public static func files(in folder: URL, limit: Int = limit) async -> [String] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let listed = try? await WorkingTreeDiff.git(["ls-files", "-z", "-co", "--exclude-standard"], in: folder)
        guard !Task.isCancelled else { return [] }
        if let listed {
            let paths = Set(listed.joined(separator: "\n").split(separator: "\0").map(String.init))
            var files: [String] = []
            for path in paths.sorted() {
                guard !Task.isCancelled else { return [] }
                // Tracked entries can outlive a rename or deletion in the working tree.
                if FileManager.default.fileExists(atPath: folder.appending(path: path).path) {
                    files.append(path)
                    if files.count == limit { break }
                }
            }
            return files
        }
        return walk(folder, limit: limit)
    }

    /// Skips hidden folders and `node_modules`, which hold more files than anyone mentions.
    static func walk(_ folder: URL, limit: Int) -> [String] {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var files: [String] = []
        for case let url as URL in walker {
            guard !Task.isCancelled else { return [] }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isFolder {
                if url.lastPathComponent.hasPrefix(".") || url.lastPathComponent == "node_modules" { walker.skipDescendants() }
                continue
            }
            files.append(String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1)))
            if files.count == limit { break }
        }
        return files.sorted()
    }
}

/// Ranks paths against what the user typed: its characters in order, anywhere in the path, with
/// runs of them and matches in the file's own name counting most.
public enum FuzzyMatch {
    /// nil when the query's characters don't all appear in order. Higher is better.
    public static func score(_ query: String, _ candidate: String) -> Int? {
        let typed = Array(query.lowercased()), original = Array(candidate)
        guard !typed.isEmpty else { return 0 }
        let lowered = original.map { Character($0.lowercased()) }
        let name = (original.lastIndex(of: "/") ?? -1) + 1
        // Matching inside the file's name is usually what was meant, even when the folders match sooner.
        let scores = [align(typed, lowered, original, from: name, name: name), align(typed, lowered, original, from: 0, name: name)]
        guard let best = scores.compactMap(\.self).max() else { return nil }
        return best * 1000 - original.count
    }

    /// The best matches first; an empty query keeps the order given.
    public static func rank(_ query: String, in candidates: [String], limit: Int = 50) -> [String] {
        guard !query.isEmpty else { return Array(candidates.prefix(limit)) }
        return candidates.compactMap { path in score(query, path).map { (path, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .prefix(limit).map(\.0)
    }

    private static func align(_ typed: [Character], _ lowered: [Character], _ original: [Character], from start: Int, name: Int) -> Int? {
        var score = 0, previous = -2, next = start
        for character in typed {
            guard next < lowered.count, let at = lowered[next...].firstIndex(of: character) else { return nil }
            score += 1
            if at == previous + 1 { score += 5 }
            if at == 0 || "/_-. ".contains(original[at - 1]) || (original[at].isUppercase && !original[at - 1].isUppercase) { score += 3 }
            if at >= name { score += 2 }
            previous = at
            next = at + 1
        }
        return score
    }
}
