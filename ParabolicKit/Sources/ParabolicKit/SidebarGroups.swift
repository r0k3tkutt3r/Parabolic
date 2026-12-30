import Foundation

/// How the sidebar sorts its folders.
public enum FolderOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case oldestFirst, newestFirst, name, recentActivity

    public var id: Self { self }

    public var title: String {
        switch self {
        case .oldestFirst: "Oldest First"
        case .newestFirst: "Newest First"
        case .name: "Name"
        case .recentActivity: "Recent Activity"
        }
    }

    /// An order from a newer version must not make the rest of workspaces.json unreadable.
    public init(from decoder: any Decoder) throws {
        let name = try? decoder.singleValueContainer().decode(String.self)
        self = name.flatMap(Self.init) ?? .oldestFirst
    }

    /// Folders that tie keep the order they came in, which is the order they were added.
    @MainActor func sorted(_ groups: [SidebarGroup]) -> [SidebarGroup] {
        switch self {
        case .oldestFirst: return groups
        case .newestFirst: return groups.reversed()
        case .name:
            let labels = ProjectLabel.labels(for: groups.map(\.workspace.folder))
            return Self.sorted(groups, by: { labels[$0.workspace.folder] ?? "" }) {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
        case .recentActivity: return Self.sorted(groups, by: \.lastActive, >)
        }
    }

    private static func sorted<Key>(_ groups: [SidebarGroup], by key: (SidebarGroup) -> Key,
                                    _ comesFirst: (Key, Key) -> Bool) -> [SidebarGroup] {
        groups.map { ($0, key($0)) }.sorted { comesFirst($0.1, $1.1) }.map(\.0)
    }
}

/// A folder in the sidebar, with the chats listed under it.
public struct SidebarGroup: Identifiable {
    public let workspace: Workspace
    public let agents: [AgentSession]
    public var id: UUID { workspace.id }

    @MainActor fileprivate var lastActive: Date {
        agents.map { $0.record.lastActive ?? $0.record.createdAt }.max() ?? .distantPast
    }
}

extension AgentStore {
    /// The sidebar's folders and chats, in its order. Only a filter finds the hidden ones.
    public func sidebarGroups(matching filter: AgentFilter = AgentFilter()) -> [SidebarGroup] {
        allGroups.compactMap { group in
            let shown = group.agents.filter {
                filter.matches(name: $0.record.name, folders: [group.workspace.name, $0.folder.lastPathComponent],
                               needsInput: $0.status == .awaitingApproval)
                    && (filter.isActive || !isHidden($0))
            }
            return filter.isActive && shown.isEmpty ? nil : SidebarGroup(workspace: group.workspace, agents: shown)
        }
    }

    /// Hidden chats included, which count for the sort too.
    var allGroups: [SidebarGroup] {
        let homes = homes
        return folderOrder.sorted(listedWorkspaces(homes).map { workspace in
            SidebarGroup(workspace: workspace, agents: sessions.filter { homes[$0.id] == workspace.id })
        })
    }

    /// Every agent listed under the folder, hidden ones included, wherever it works.
    func agents(under workspace: Workspace) -> [AgentSession] {
        let homes = homes
        return sessions.filter { homes[$0.id] == workspace.id }
    }

    /// The folders the sidebar lists, oldest first whatever the sort order.
    public var listedFolders: [URL] { listedWorkspaces(homes).map(\.folder) }

    /// The label of the folder an agent works in, when it's listed under another one.
    public func otherFolder(of session: AgentSession) -> String? {
        guard let home = homes[session.id], home != session.record.workspaceID,
              let own = workspaces.first(where: { $0.id == session.record.workspaceID }) else { return nil }
        // Among all folders, since two that workers were given can share a name.
        return ProjectLabel.labels(for: workspaces.map(\.folder))[own.folder]
    }

    /// The workspace each agent is listed under: its own, or its parent's home if its own is only there for workers.
    var homes: [AgentID: UUID] {
        let records = Dictionary(sessions.map { ($0.id, $0.record) }, uniquingKeysWith: { first, _ in first })
        let forWorkers = Set(workspaces.filter { $0.isForWorkers == true }.map(\.id))
        return records.mapValues { record in
            var last = record
            // A hand-edited file can hold a circle, which the walk must come out of.
            var seen: Set<AgentID> = [record.id]
            while last.isWorker == true, forWorkers.contains(last.workspaceID),
                  let parent = last.parent.flatMap({ records[$0] }), seen.insert(parent.id).inserted {
                last = parent
            }
            return last.workspaceID
        }
    }

    private func listedWorkspaces(_ homes: [AgentID: UUID]) -> [Workspace] {
        let inUse = Set(homes.values)
        return workspaces.filter { $0.isForWorkers != true || inUse.contains($0.id) }
    }
}
