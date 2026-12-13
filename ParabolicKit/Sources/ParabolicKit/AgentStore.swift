import Foundation
import Observation

/// Live state for one agent: its record, transcript, and harness connection.
@MainActor @Observable
public final class AgentSession: Identifiable {
    public let id: AgentID
    public internal(set) var record: AgentRecord
    public internal(set) var transcript = Transcript()
    public var status: AgentStatus { transcript.status }

    init(record: AgentRecord) {
        self.id = record.id
        self.record = record
    }

    /// Starts (or resumes) the harness if needed, then sends the text as a user message.
    public func send(_ text: String) { fatalError("M1") }
    public func interrupt() { fatalError("M1") }
}

/// The registry of workspaces and agents. Persists to `root/workspaces.json` and
/// `root/sessions/<agent-id>.jsonl`.
@MainActor @Observable
public final class AgentStore {
    public private(set) var workspaces: [Workspace] = []
    public private(set) var sessions: [AgentSession] = []

    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Parabolic", directoryHint: .isDirectory)
    }

    public init(root: URL = AgentStore.defaultRoot,
                makeHarness: @escaping @Sendable (HarnessKind) -> any Harness = AgentStore.liveHarness) {
        fatalError("M1")
    }

    public nonisolated static func liveHarness(_ kind: HarnessKind) -> any Harness { fatalError("M1") }

    public static func models(for kind: HarnessKind) -> [String] {
        switch kind {
        case .claude: ["opus", "sonnet", "haiku"]
        case .codex: []
        }
    }

    public func agents(in workspace: Workspace) -> [AgentSession] {
        sessions.filter { $0.record.workspaceID == workspace.id }
    }

    public func session(_ id: AgentID) -> AgentSession? { sessions.first { $0.id == id } }

    /// Adds the folder as a workspace, or returns the existing one for that folder.
    @discardableResult
    public func addWorkspace(folder: URL) -> Workspace { fatalError("M1") }

    @discardableResult
    public func createAgent(harness: HarnessKind, model: String, folder: URL, name: String? = nil) -> AgentSession {
        fatalError("M1")
    }

    public func removeAgent(_ id: AgentID) { fatalError("M1") }

    /// Stops every harness process. Call from applicationWillTerminate.
    public func shutdown() { fatalError("M1") }
}
