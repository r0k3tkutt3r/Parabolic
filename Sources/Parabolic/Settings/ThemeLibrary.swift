import Foundation
import Observation
import ParabolicKit

/// The theme files in `Application Support/Parabolic/Themes`, one `<name>.json` each. Built-in
/// themes are written there on first launch so they can be copied and edited like any other.
/// The folder is watched, so a file saved in another editor applies at once.
@MainActor @Observable
final class ThemeLibrary {
    private(set) var themes: [ThemeFile] = []

    @ObservationIgnored let folder: URL
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
    /// Debounced writes, one per theme, so editing two themes in a row loses neither.
    @ObservationIgnored private var pendingSaves: [String: Task<Void, Never>] = [:]
    /// A folder change arrived while a write was pending; reload once the writes land.
    @ObservationIgnored private var reloadWhenSaved = false

    init(folder: URL = AgentStore.defaultRoot.appending(path: "Themes", directoryHint: .isDirectory)) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let versionKey = "builtInThemesVersion"
        let outdated = UserDefaults.standard.integer(forKey: versionKey) < ThemeFile.builtInVersion
        for theme in ThemeFile.builtIn where outdated || !FileManager.default.fileExists(atPath: url(for: theme.name).path) {
            write(theme)
        }
        UserDefaults.standard.set(ThemeFile.builtInVersion, forKey: versionKey)
        reload()
        watch()
    }

    func theme(named name: String) -> Theme {
        Theme(themes.first { $0.name == name } ?? themes.first ?? .parabolic)
    }

    func isBuiltIn(_ name: String) -> Bool { ThemeFile.builtIn.contains { $0.name == name } }

    func url(for name: String) -> URL { folder.appending(path: "\(name).json") }

    /// Applies at once; the file is written when edits pause, so dragging a color well stays smooth.
    func setColor(_ pair: ColorPair, for token: ColorToken, in name: String) {
        guard let index = themes.firstIndex(where: { $0.name == name }) else { return }
        themes[index].colors[token] = pair
        let theme = themes[index]
        pendingSaves[name]?.cancel()
        pendingSaves[name] = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            write(theme)
            pendingSaves[name] = nil
            if pendingSaves.isEmpty && reloadWhenSaved {
                reloadWhenSaved = false
                reload()
            }
        }
    }

    /// Copies a theme under a free name and returns that name.
    func duplicate(_ name: String) -> String {
        var source = Theme(themes.first { $0.name == name } ?? .parabolic).file
        var copy = "\(name) Copy"
        var n = 2
        while themes.contains(where: { $0.name == copy }) { copy = "\(name) Copy \(n)"; n += 1 }
        source.name = copy
        write(source)
        reload()
        return copy
    }

    func restoreBuiltIn(_ name: String) {
        guard let original = ThemeFile.builtIn.first(where: { $0.name == name }) else { return }
        cancelSave(name)
        write(original)
        reload()
    }

    func moveToTrash(_ name: String) {
        guard !isBuiltIn(name) else { return }
        cancelSave(name)
        try? FileManager.default.trashItem(at: url(for: name), resultingItemURL: nil)
        reload()
    }

    /// A file that doesn't decode is skipped, not fatal: a half-edited theme mustn't break the app.
    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let loaded = files.filter { $0.pathExtension == "json" }.compactMap { url -> ThemeFile? in
            guard var theme = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(ThemeFile.self, from: $0) })
            else { return nil }
            theme.name = url.deletingPathExtension().lastPathComponent
            return theme
        }
        let sorted = loaded.sorted { lhs, rhs in
            let l = ThemeFile.builtIn.firstIndex { $0.name == lhs.name } ?? .max
            let r = ThemeFile.builtIn.firstIndex { $0.name == rhs.name } ?? .max
            return l != r ? l < r : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if sorted != themes { themes = sorted }
    }

    private func cancelSave(_ name: String) {
        pendingSaves[name]?.cancel()
        pendingSaves[name] = nil
    }

    private func write(_ theme: ThemeFile) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(theme) else { return }
        try? data.write(to: url(for: theme.name), options: .atomic)
    }

    private func watch() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.pendingSaves.isEmpty { self.reload() } else { self.reloadWhenSaved = true }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
