import Observation

/// The models `model/list` reports, loaded once in the background. Observable, so a view that read
/// the empty list re-renders when it fills.
@MainActor @Observable
final class CodexModels {
    static let shared = CodexModels()

    private(set) var ids: [String] = []
    @ObservationIgnored private var loading = false

    func load(from server: CodexAppServer) {
        guard ids.isEmpty, !loading else { return }
        loading = true
        Task {
            ids = (try? await server.models()) ?? []
            loading = false
        }
    }
}
