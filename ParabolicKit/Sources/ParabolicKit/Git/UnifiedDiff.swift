import Foundation

/// One file of a `git diff`, as the patch describes it.
struct FilePatch: Hashable, Sendable {
    /// nil for a file the patch creates.
    var oldPath: String?
    /// nil for a file the patch deletes.
    var newPath: String?
    var oldMode: String?
    var newMode: String?
    var body: FileDiff.Body = .hunks([])

    var path: String { newPath ?? oldPath ?? "" }
}

public struct Hunk: Hashable, Sendable {
    public let header: String
    public var lines: [DiffLine]
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case context, added, removed, noNewlineAtEnd }
    public let kind: Kind
    /// Without the column that marks the kind.
    public let text: String
    public let oldNumber: Int?
    public let newNumber: Int?
}

/// Parses `git diff` output: renames, copies, mode changes, binary files, the no-newline marker,
/// and the combined diffs git shows for a file with merge conflicts.
enum UnifiedDiff {
    static func parse(_ text: String) -> [FilePatch] {
        var files: [FilePatch] = []
        var file: FilePatch?
        var hunks: [Hunk] = []
        // Parents of a combined diff mark each line with one column apiece.
        var columns = 1
        var oldLine = 0, newLine = 0

        func finish() {
            guard var done = file else { return }
            if case .hunks = done.body { done.body = .hunks(hunks) }
            files.append(done)
            file = nil
            hunks = []
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("diff --git ") {
                finish()
                let (old, new) = headerPaths(String(line.dropFirst("diff --git ".count)))
                file = FilePatch(oldPath: old, newPath: new)
                columns = 1
            } else if line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
                finish()
                let path = unquote(String(line.drop { $0 != " " }.dropFirst().drop { $0 != " " }.dropFirst()))
                file = FilePatch(oldPath: path, newPath: path)
                columns = 2
            } else if file == nil {
                continue
            } else if line.hasPrefix("@") {
                let at = line.prefix { $0 == "@" }.count
                columns = at - 1
                let ranges = line.dropFirst(at).split(separator: " ")
                oldLine = ranges.first.flatMap(start) ?? 0
                newLine = ranges.dropFirst(columns).first.flatMap(start) ?? 0
                hunks.append(Hunk(header: line, lines: []))
            } else if !hunks.isEmpty {
                guard let kind = kind(of: line, columns: columns) else { continue }
                let text = kind == .noNewlineAtEnd ? "No newline at end of file" : String(line.dropFirst(columns))
                let numbers: (Int?, Int?) = switch kind {
                case .context: (oldLine, newLine)
                case .added: (nil, newLine)
                case .removed: (oldLine, nil)
                case .noNewlineAtEnd: (nil, nil)
                }
                hunks[hunks.count - 1].lines.append(DiffLine(kind: kind, text: text, oldNumber: columns == 1 ? numbers.0 : nil,
                                                             newNumber: numbers.1))
                if kind == .context || kind == .removed { oldLine += 1 }
                if kind == .context || kind == .added { newLine += 1 }
            } else {
                header(line, into: &file!)
            }
        }
        finish()
        return files
    }

    private static func header(_ line: String, into file: inout FilePatch) {
        func value(after prefix: String) -> String? {
            line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
        }
        if let path = value(after: "rename from ") ?? value(after: "copy from ") {
            file.oldPath = unquote(path)
        } else if let path = value(after: "rename to ") ?? value(after: "copy to ") {
            file.newPath = unquote(path)
        } else if let mode = value(after: "new file mode ") {
            file.oldPath = nil
            file.newMode = mode
        } else if let mode = value(after: "deleted file mode ") {
            file.newPath = nil
            file.oldMode = mode
        } else if let mode = value(after: "old mode ") {
            file.oldMode = mode
        } else if let mode = value(after: "new mode ") {
            file.newMode = mode
        } else if let path = value(after: "--- ") {
            file.oldPath = side(path)
        } else if let path = value(after: "+++ ") {
            file.newPath = side(path)
        } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
            file.body = .binary
        }
    }

    private static func kind(of line: String, columns: Int) -> DiffLine.Kind? {
        if line.hasPrefix("\\") { return .noNewlineAtEnd }
        guard !line.isEmpty else { return nil }
        let marks = line.prefix(columns)
        if marks.contains("+") { return .added }
        if marks.contains("-") { return .removed }
        if marks.allSatisfy({ $0 == " " }) { return .context }
        return nil
    }

    /// `-12,3` or `+7` to its first line number.
    private static func start(_ range: Substring) -> Int? {
        Int(range.dropFirst().prefix { $0 != "," })
    }

    /// A `---` or `+++` path without its `a/` or `b/`, or nil for `/dev/null`. Git ends a path that
    /// has a space with a tab.
    private static func side(_ raw: String) -> String? {
        let path = unquote(raw.hasSuffix("\t") ? String(raw.dropLast()) : raw)
        if path == "/dev/null" { return nil }
        return path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }

    /// `a/x b/y` from a `diff --git` line. Unquoted paths with spaces are ambiguous, so this takes the
    /// split where both halves name the same file, which holds for everything but a rename, and a
    /// rename names its paths again on lines of their own.
    private static func headerPaths(_ rest: String) -> (String?, String?) {
        if rest.hasPrefix("\"") {
            guard let end = closingQuote(in: rest) else { return (nil, nil) }
            let old = unquote(String(rest[...end]))
            let new = unquote(String(rest[rest.index(after: end)...]).trimmingCharacters(in: .whitespaces))
            return (strip(old), strip(new))
        }
        let length = rest.count
        if length % 2 == 1 {
            let half = (length - 1) / 2
            let old = String(rest.prefix(half)), new = String(rest.suffix(half))
            if old.dropFirst(2) == new.dropFirst(2) { return (strip(old), strip(new)) }
        }
        guard let split = rest.range(of: " b/") else { return (strip(rest), strip(rest)) }
        return (strip(String(rest[..<split.lowerBound])), String(rest[split.upperBound...]))
    }

    private static func strip(_ path: String) -> String {
        path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }

    private static func closingQuote(in text: String) -> String.Index? {
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            if text[index] == "\\" { index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex; continue }
            if text[index] == "\"" { return index }
            index = text.index(after: index)
        }
        return nil
    }

    /// Git quotes a path with control characters, quotes or backslashes as a C string, with any
    /// other bytes it was told to escape as octal.
    static func unquote(_ text: String) -> String {
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
        var bytes: [UInt8] = []
        var characters = Array(text.utf8.dropFirst().dropLast())[...]
        while let byte = characters.popFirst() {
            guard byte == UInt8(ascii: "\\"), let next = characters.popFirst() else { bytes.append(byte); continue }
            switch next {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "a"): bytes.append(0x07)
            case UInt8(ascii: "b"): bytes.append(0x08)
            case UInt8(ascii: "f"): bytes.append(0x0C)
            case UInt8(ascii: "v"): bytes.append(0x0B)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = next - UInt8(ascii: "0")
                for _ in 0..<2 {
                    guard let digit = characters.first, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) else { break }
                    value = value &* 8 &+ (digit - UInt8(ascii: "0"))
                    characters.removeFirst()
                }
                bytes.append(value)
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
