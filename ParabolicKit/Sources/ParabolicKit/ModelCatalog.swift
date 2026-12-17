import Foundation
import Observation

/// Each harness's model list, loaded once in the background from the harness itself. Observable,
/// so a picker that read the stand-in list re-renders when the real one arrives.
@MainActor @Observable
public final class ModelCatalog {
    public static let shared = ModelCatalog()

    private var loaded: [HarnessKind: [ModelOption]] = [:]
    @ObservationIgnored private var loading: [HarnessKind: Task<Void, Never>] = [:]

    /// The harness's models; until its list arrives, Claude's aliases stand in and Codex has none.
    public func options(for kind: HarnessKind) -> [ModelOption] {
        load(kind)
        return loaded[kind] ?? Self.standIn(kind)
    }

    /// The same, once the harness has answered or failed to.
    func loadedOptions(for kind: HarnessKind) async -> [ModelOption] {
        load(kind)
        await loading[kind]?.value
        return options(for: kind)
    }

    private func load(_ kind: HarnessKind) {
        guard loaded[kind] == nil, loading[kind] == nil else { return }
        loading[kind] = Task {
            let options = try? await Self.fetch(kind)
            if let options, !options.isEmpty { loaded[kind] = options }
            loading[kind] = nil
        }
    }

    private static func fetch(_ kind: HarnessKind) async throws -> [ModelOption] {
        switch kind {
        case .claude: try await ClaudeModels.load(ledger: ProcessLedger(file: AgentStore.defaultRoot.appending(path: "pids")))
        case .codex: try await AgentStore.codexServer.models()
        }
    }

    private static func standIn(_ kind: HarnessKind) -> [ModelOption] {
        switch kind {
        case .claude: [ModelOption(id: "opus", displayName: "Opus", isDefault: true),
                       ModelOption(id: "sonnet", displayName: "Sonnet"),
                       ModelOption(id: "haiku", displayName: "Haiku")]
        case .codex: []
        }
    }
}
