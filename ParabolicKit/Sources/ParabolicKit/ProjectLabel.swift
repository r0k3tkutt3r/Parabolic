import Foundation

/// Names for project folders that can be told apart, though two may share a last component.
public enum ProjectLabel {
    /// The shortest ending of each folder's path that no other folder here ends with; its whole path
    /// when there is none.
    public static func labels(for folders: [URL]) -> [URL: String] {
        let paths = folders.map { $0.standardizedFileURL.pathComponents.filter { $0 != "/" } }
        return Dictionary(zip(folders, paths).map { folder, path in
            let unique = path.indices.reversed().lazy.map { path[$0...] }.first { ending in
                !paths.contains { $0 != path && $0.suffix(ending.count) == ending }
            }
            return (folder, unique?.joined(separator: "/") ?? "/" + path.joined(separator: "/"))
        }, uniquingKeysWith: { first, _ in first })
    }
}
