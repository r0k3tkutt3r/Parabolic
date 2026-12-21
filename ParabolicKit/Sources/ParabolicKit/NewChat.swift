import Foundation

/// One thing that keeps a new chat's first message from being sent.
public enum NewChatBlocker: Equatable, Sendable {
    case noFolder
    case missingFolder(URL)
    case loadingModels(HarnessKind)
    case modelsUnavailable(HarnessKind, ModelListFailure)

    public var reason: String {
        switch self {
        case .noFolder:
            "Choose a project to start."
        case .missingFolder(let folder):
            "“\(folder.lastPathComponent)” isn’t there anymore. Choose another project."
        case .loadingModels(let harness):
            "Loading \(harness.displayName) models…"
        case .modelsUnavailable(let harness, .cliNotFound):
            "Parabolic can’t find the \(harness.command) command. Install it, then try again."
        case .modelsUnavailable(let harness, .empty):
            "\(harness.displayName) listed no models. Run \(harness.command) in Terminal to sign in, then try again."
        case .modelsUnavailable(let harness, .failed(let why)):
            "Couldn’t load \(harness.displayName) models: \(why) If you’re signed out, run \(harness.command) in Terminal, then try again."
        }
    }
}

private extension HarnessKind {
    var command: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        }
    }
}

/// Whether a new chat can send, and if not, what stands in the way.
public struct NewChatReadiness: Equatable, Sendable {
    public let folderBlocker: NewChatBlocker?
    public let modelBlocker: NewChatBlocker?

    /// The one to name first: without a project there is nothing to send to.
    public var blocker: NewChatBlocker? { folderBlocker ?? modelBlocker }

    /// `model` is empty while none is known: nothing picked, saved or listed.
    public init(folder: URL?, lostFolder: URL?, harness: HarnessKind, models: ModelAvailability, model: String) {
        folderBlocker = folder != nil ? nil : lostFolder.map(NewChatBlocker.missingFolder) ?? .noFolder
        modelBlocker = switch models {
        case .unavailable(let failure): .modelsUnavailable(harness, failure)
        case .loading where model.isEmpty: .loadingModels(harness)
        case .ready where model.isEmpty: .modelsUnavailable(harness, .empty)
        case .loading, .ready: nil
        }
    }
}
