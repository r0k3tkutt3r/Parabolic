import AppKit

/// What a page asks of the person using it.
struct PageQuestion: Equatable {
    enum Kind: Equatable {
        case alert, confirm
        case prompt(suggested: String)
    }

    let kind: Kind
    /// The site asking.
    let host: String
    let text: String
}

/// How the browser reaches the person in front of it.
struct PageDialogs {
    /// nil when they cancel; the text for a prompt.
    var ask: (PageQuestion, NSWindow) async -> String? = { await SheetStack.of($1).ask($0) }
    var pickFiles: (_ several: Bool, _ folders: Bool, NSWindow) async -> [URL]? = { await SheetStack.of($2).pickFiles(several: $0, folders: $1) }
    var downloads = URL.downloadsDirectory
}

/// The system's own dialogs, as sheets on the pane's window.
private struct SheetStack {
    let window: NSWindow
    static func of(_ window: NSWindow) -> SheetStack { SheetStack(window: window) }

    func ask(_ question: PageQuestion) async -> String? {
        let alert = NSAlert()
        alert.messageText = question.host.isEmpty ? "This page says" : "\(question.host) says"
        // A page could fill the screen with it.
        alert.informativeText = String(question.text.prefix(2_000))
        alert.addButton(withTitle: "OK")
        if question.kind != .alert { alert.addButton(withTitle: "Cancel") }
        var field: NSTextField?
        if case .prompt(let suggested) = question.kind {
            let input = NSTextField(string: suggested)
            input.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
            field = input
        }
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return field?.stringValue ?? ""
    }

    func pickFiles(several: Bool, folders: Bool) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = several
        panel.canChooseDirectories = folders
        panel.canChooseFiles = true
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
}

nonisolated enum DownloadName {
    /// The name a server suggested, made safe: no folders, hidden files or characters that disguise the extension.
    static func safe(_ suggested: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(.illegalCharacters).union(.newlines)
        var name = String(String.UnicodeScalarView(suggested.unicodeScalars.filter {
            !forbidden.contains($0) && $0.properties.generalCategory != .format
        }))
        name = name.replacing("/", with: "-").replacing(":", with: "-")
        name = String(name.trimmingCharacters(in: .whitespaces).drop { $0 == "." })
        let file = name as NSString
        let ending = file.pathExtension.count <= 20 && !file.pathExtension.isEmpty ? ".\(file.pathExtension)" : ""
        var stem = String(name.dropLast(ending.count))
        // A file name holds 255 bytes, and a number may still be added.
        while stem.utf8.count + ending.utf8.count > 240 { stem.removeLast() }
        return stem.isEmpty ? "download\(ending)" : stem + ending
    }

    /// A name in the folder that nothing has yet: "report.pdf", then "report 2.pdf".
    static func free(_ name: String, in folder: URL, taken: Set<URL> = []) -> URL {
        let file = name as NSString, ending = file.pathExtension.isEmpty ? "" : ".\(file.pathExtension)"
        var candidate = folder.appending(path: name), number = 2
        while taken.contains(candidate) || (try? candidate.checkResourceIsReachable()) == true || isLink(candidate) {
            candidate = folder.appending(path: "\(file.deletingPathExtension) \(number)\(ending)")
            number += 1
        }
        return candidate
    }

    /// Also a link whose target is gone, which would otherwise be written through.
    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}
