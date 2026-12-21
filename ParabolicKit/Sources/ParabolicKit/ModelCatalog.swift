import Foundation
import Observation

/// Whether a harness has a model to start an agent on.
public enum ModelAvailability: Equatable, Sendable {
    case loading
    case ready
    case unavailable(ModelListFailure)
}

public enum ModelListFailure: Equatable, Sendable {
    case cliNotFound
    /// The harness answered with no models.
    case empty
    case failed(String)
}

/// Each harness's model list, loaded once in the background from the harness itself. Observable,
/// so a picker that read the stand-in list re-renders when the real one arrives.
@MainActor @Observable
public final class ModelCatalog {
    public static let shared = ModelCatalog()

    private var loaded: [HarnessKind: [ModelOption]] = [:]
    /// Why a load came to nothing. It isn't tried again until `reload`, or each reading of the
    /// list would start it over.
    private var failures: [HarnessKind: ModelListFailure] = [:]
    private var reloading: Set<HarnessKind> = []
    @ObservationIgnored private var loading: [HarnessKind: Task<Void, Never>] = [:]
    @ObservationIgnored private let fetch: @MainActor (HarnessKind) async throws -> [ModelOption]

    init(fetch: @escaping @MainActor (HarnessKind) async throws -> [ModelOption] = ModelCatalog.fetch) {
        self.fetch = fetch
    }

    /// The harness's models; until its list arrives, Claude's aliases stand in and Codex has none.
    public func options(for kind: HarnessKind) -> [ModelOption] {
        load(kind)
        return loaded[kind] ?? Self.standIn(kind)
    }

    /// Claude's stand-ins serve when its list can't be read, but not when there's no CLI to run them.
    public func availability(for kind: HarnessKind) -> ModelAvailability {
        load(kind)
        if reloading.contains(kind) { return .loading }
        let hasStandIn = !Self.standIn(kind).isEmpty
        if let failure = failures[kind], failure == .cliNotFound || !hasStandIn { return .unavailable(failure) }
        return loaded[kind] != nil || hasStandIn ? .ready : .loading
    }

    /// Asks again a harness that came to nothing.
    public func reload(_ kind: HarnessKind) {
        guard failures.removeValue(forKey: kind) != nil else { return }
        reloading.insert(kind)
        load(kind)
    }

    /// The same as `options`, once the harness has answered or failed to.
    func loadedOptions(for kind: HarnessKind) async -> [ModelOption] {
        reload(kind)
        load(kind)
        await loading[kind]?.value
        return options(for: kind)
    }

    private func load(_ kind: HarnessKind) {
        guard loaded[kind] == nil, loading[kind] == nil, failures[kind] == nil else { return }
        loading[kind] = Task {
            do {
                let options = try await fetch(kind)
                if options.isEmpty { failures[kind] = .empty } else { loaded[kind] = options }
            } catch ClaudeHarness.Failure.cliNotFound, CodexAppServer.Failure.cliNotFound {
                failures[kind] = .cliNotFound
            } catch {
                failures[kind] = .failed(String(describing: error))
            }
            reloading.remove(kind)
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
