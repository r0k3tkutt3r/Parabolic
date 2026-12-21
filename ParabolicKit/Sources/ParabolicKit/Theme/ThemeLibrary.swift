import Foundation
import Observation

/// The themes in `Application Support/Parabolic/Themes`, one `<name>.json` each. Built-in themes
/// are written there on first launch so they can be copied and edited like any other. The folder
/// is watched, so a file saved in another editor applies at once.
@MainActor @Observable
public final class ThemeLibrary {
    public private(set) var themes: [ThemeFile] = []
    /// What is wrong with a theme file, until it's fixed, retried or dismissed.
    public var problems: [ThemeProblem] { failures + unreadable }

    /// Problems reading the folder, replaced on every reload.
    private var unreadable: [ThemeProblem] = []
    /// Saves and moves to the Trash that didn't happen.
    private var failures: [ThemeProblem] = []

    @ObservationIgnored private let folder: ThemeFolder
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
    /// Debounced writes, one per theme, so editing two themes in a row loses neither.
    @ObservationIgnored private var pending: [String: (theme: ThemeFile, task: Task<Void, Never>)] = [:]
    /// What failed to save, for Retry.
    @ObservationIgnored private var unwritten: [String: ThemeFile] = [:]
    /// Color edits that are on screen but not on disk, which a reload must not drop.
    @ObservationIgnored private var unsavedEdits: [String: ThemeFile] = [:]

    public init(folder: ThemeFolder = ThemeFolder(url: AgentStore.defaultRoot.appending(path: "Themes", directoryHint: .isDirectory)),
                defaults: UserDefaults = .standard, root: URL = AgentStore.defaultRoot,
                saveDelay: Duration = .milliseconds(300)) {
        self.folder = folder
        self.saveDelay = saveDelay
        // Seeding writes the version key, which would make a first launch look like a later one.
        InstallHistory.settleLook(defaults: defaults, root: root)
        let outdated = defaults.integer(forKey: InstallHistory.themeVersionKey) < ThemeFile.builtInVersion
        for problem in folder.seed(outdated: outdated) {
            record(problem)
            unwritten[problem.theme] = ThemeFile.builtIn.first { $0.name == problem.theme }
        }
        // Left behind after a failed write, so the next launch tries again.
        if failures.isEmpty { defaults.set(ThemeFile.builtInVersion, forKey: InstallHistory.themeVersionKey) }
        reload()
        watch()
    }

    /// The named theme, or Parabolic if there is no such file.
    public func file(named name: String) -> ThemeFile {
        themes.first { $0.name == name } ?? themes.first { $0.name == ThemeFile.parabolic.name } ?? .parabolic
    }

    public func isBuiltIn(_ name: String) -> Bool { ThemeFile.builtIn.contains { $0.name == name } }

    public func isUnreadable(_ name: String) -> Bool { unreadable.contains { $0.theme == name && $0.kind == .unreadable } }

    public func url(for name: String) -> URL { folder.fileURL(for: name) }

    public var folderURL: URL { folder.url }

    /// Applies at once; the file is written when edits pause, so dragging a color well stays smooth.
    /// A file that doesn't read is left for its author to fix.
    public func setColor(_ pair: ColorPair, for token: ColorToken, in name: String) {
        guard !isUnreadable(name), let index = themes.firstIndex(where: { $0.name == name }) else { return }
        themes[index].colors[token] = pair
        pending[name]?.task.cancel()
        let task = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush(name)
        }
        pending[name] = (themes[index], task)
    }

    /// Returns once every edit made so far has been written or has failed.
    func finishSaving() async {
        for edit in pending.values { await edit.task.value }
    }

    /// Copies a theme under a free name and returns that name, or nil if it couldn't be written.
    public func duplicate(_ name: String) -> String? {
        var source = file(named: name).resolved
        var copy = "\(name) Copy"
        var n = 2
        // A file that doesn't read isn't listed, and must not be written over.
        while themes.contains(where: { $0.name == copy }) || FileManager.default.fileExists(atPath: url(for: copy).path) {
            copy = "\(name) Copy \(n)"
            n += 1
        }
        source.name = copy
        guard write(source) else { return nil }
        reload()
        return copy
    }

    @discardableResult
    public func restoreBuiltIn(_ name: String) -> Bool {
        guard let original = ThemeFile.builtIn.first(where: { $0.name == name }) else { return false }
        flush(name)
        guard write(original) else { return false }
        reload()
        return true
    }

    @discardableResult
    public func moveToTrash(_ name: String) -> Bool {
        guard !isBuiltIn(name) else { return false }
        // Written first, so a failed move keeps the latest colors.
        flush(name)
        if let problem = folder.trash(name) {
            record(problem)
            return false
        }
        failures.removeAll { $0.theme == name }
        unwritten[name] = nil
        unsavedEdits[name] = nil
        themes.removeAll { $0.name == name }
        reload()
        return true
    }

    /// Tries again whatever `problem` was about, and says whether it worked.
    @discardableResult
    public func retry(_ problem: ThemeProblem) -> Bool {
        switch problem.kind {
        case .saveFailed:
            guard let theme = unwritten[problem.theme], write(theme, isEdit: unsavedEdits[theme.name] != nil) else { return false }
            reload()
            return true
        case .trashFailed:
            return moveToTrash(problem.theme)
        case .unreadable, .badColors:
            reload()
            return !problems.contains { $0.id == problem.id }
        }
    }

    /// Gives up on a failed save or move, going back to what is on disk.
    public func dismiss(_ problem: ThemeProblem) {
        failures.removeAll { $0.id == problem.id }
        if problem.kind == .saveFailed {
            unwritten[problem.theme] = nil
            unsavedEdits[problem.theme] = nil
        }
        reload()
    }

    public func reload() {
        let loaded = folder.load(keeping: themes)
        let shown = loaded.themes.map { pending[$0.name]?.theme ?? unsavedEdits[$0.name] ?? $0 }
        if shown != themes { themes = shown }
        if loaded.problems != unreadable { unreadable = loaded.problems }
    }

    private func flush(_ name: String) {
        guard let edit = pending.removeValue(forKey: name) else { return }
        edit.task.cancel()
        write(edit.theme, isEdit: true)
    }

    @discardableResult
    private func write(_ theme: ThemeFile, isEdit: Bool = false) -> Bool {
        if let problem = folder.save(theme) {
            record(problem)
            unwritten[theme.name] = theme
            if isEdit { unsavedEdits[theme.name] = theme }
            return false
        }
        failures.removeAll { $0.theme == theme.name && $0.kind == .saveFailed }
        unwritten[theme.name] = nil
        unsavedEdits[theme.name] = nil
        return true
    }

    private func record(_ problem: ThemeProblem) {
        failures.removeAll { $0.id == problem.id }
        failures.append(problem)
    }

    private func watch() {
        let fd = open(folder.url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
