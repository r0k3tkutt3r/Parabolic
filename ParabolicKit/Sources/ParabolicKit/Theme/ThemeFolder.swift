import Foundation

/// Something wrong with a theme file, in words a person can act on.
public struct ThemeProblem: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// The file can't be opened or isn't valid JSON for a theme. The last good copy stays in use.
        case unreadable
        /// The theme loaded, but some colors don't parse and fall back to Parabolic's.
        case badColors
        case saveFailed
        case trashFailed
    }

    public let kind: Kind
    /// The theme's name, which is also its file's name without `.json`.
    public let theme: String
    public let message: String

    public var id: String { "\(theme)-\(kind)" }
    public var fileName: String { "\(theme).json" }

    public var title: String {
        switch kind {
        case .unreadable: "\(fileName) can't be read"
        case .badColors: "\(fileName) has colors that aren't valid"
        case .saveFailed: "\(fileName) wasn't saved"
        case .trashFailed: "\(fileName) wasn't moved to the Trash"
        }
    }
}

/// The `<name>.json` files of one themes folder. Every operation says what happened: a failure
/// comes back as a `ThemeProblem` and is never swallowed, so nothing reports a save that didn't land.
public struct ThemeFolder: Sendable {
    public let url: URL
    private let moveToTrash: @Sendable (URL) throws -> Void

    /// `trash` moves a file out of the folder. Tests pass their own so no real Trash is touched.
    public init(url: URL, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.url = url
        moveToTrash = trash
    }

    public func fileURL(for name: String) -> URL { url.appending(path: "\(name).json") }

    public struct Loaded: Sendable {
        public var themes: [ThemeFile]
        public var problems: [ThemeProblem]
    }

    /// Reads every theme. A file that fails keeps the copy in `previous` under the same name, if
    /// there is one, so a half-edited file doesn't make a theme vanish.
    public func load(keeping previous: [ThemeFile] = []) -> Loaded {
        // A folder that can't be listed says nothing about the themes, so they stay.
        guard let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else {
            return Loaded(themes: previous, problems: [])
        }
        var themes: [ThemeFile] = []
        var problems: [ThemeProblem] = []
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            do {
                var theme = try JSONDecoder().decode(ThemeFile.self, from: Data(contentsOf: file))
                theme.name = name
                themes.append(theme)
                let bad = theme.invalidColors
                if !bad.isEmpty {
                    let list = bad.prefix(3).map { "\($0.token.label) (\($0.hex))" }.formatted()
                    problems.append(ThemeProblem(kind: .badColors, theme: name,
                                                 message: "\(bad.count == 1 ? "A color isn't" : "Some colors aren't") valid: \(list). A default is used instead."))
                }
            } catch {
                problems.append(ThemeProblem(kind: .unreadable, theme: name, message: Self.describe(error)))
                if let kept = previous.first(where: { $0.name == name }) { themes.append(kept) }
            }
        }
        return Loaded(themes: Self.ordered(themes), problems: problems)
    }

    public func save(_ theme: ThemeFile) -> ThemeProblem? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try encoder.encode(theme).write(to: fileURL(for: theme.name), options: .atomic)
            return nil
        } catch {
            return ThemeProblem(kind: .saveFailed, theme: theme.name, message: Self.describe(error))
        }
    }

    public func trash(_ name: String) -> ThemeProblem? {
        do {
            try moveToTrash(fileURL(for: name))
            return nil
        } catch {
            return ThemeProblem(kind: .trashFailed, theme: name, message: Self.describe(error))
        }
    }

    /// Writes the built-in themes a build ships. A missing one is written. When `outdated`, a file
    /// that still equals a palette an earlier build shipped is rewritten with the new one. A file
    /// the person edited, or one that doesn't read, is left alone.
    public func seed(_ builtIns: [ThemeFile] = ThemeFile.builtIn, outdated: Bool) -> [ThemeProblem] {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return builtIns.compactMap { theme in
            let path = fileURL(for: theme.name)
            if FileManager.default.fileExists(atPath: path.path) {
                guard outdated, let onDisk = (try? Data(contentsOf: path)).flatMap({ try? JSONDecoder().decode(ThemeFile.self, from: $0) }),
                      ThemeFile.retired.contains(where: { $0.name == theme.name && $0.colors == onDisk.colors })
                else { return nil }
            }
            return save(theme)
        }
    }

    static func ordered(_ themes: [ThemeFile]) -> [ThemeFile] {
        themes.sorted { lhs, rhs in
            let l = ThemeFile.builtIn.firstIndex { $0.name == lhs.name } ?? .max
            let r = ThemeFile.builtIn.firstIndex { $0.name == rhs.name } ?? .max
            return l != r ? l < r : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func describe(_ error: any Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .dataCorrupted(let context):
                let underlying = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
                return underlying ?? "The file isn't valid JSON."
            case .keyNotFound(let key, _): return "The file has no \"\(key.stringValue)\" section."
            case .typeMismatch, .valueNotFound: return "A color isn't written as { \"light\": \"#RRGGBB\", \"dark\": \"#RRGGBB\" }."
            @unknown default: return "The file isn't a theme."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
