import Foundation

/// The agent's checklist, rebuilt from its todo tools: `TodoWrite` sends the whole list, while
/// `TaskCreate` and `TaskUpdate` change one entry and say in their result whether it took.
struct ClaudeTodos: Sendable {
    private(set) var items: [TodoItem] = []
    /// Calls still waiting on their result.
    private var calls: [String: (name: String, input: JSONValue)] = [:]

    static let tools: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate"]

    mutating func started(_ id: String, name: String, input: JSONValue) {
        if Self.tools.contains(name) { calls[id] = (name, input) }
    }

    /// The new list, or nil when the call changed nothing.
    mutating func finished(_ id: String, output: String, failed: Bool) -> [TodoItem]? {
        guard let call = calls.removeValue(forKey: id), !failed else { return nil }
        switch call.name {
        case "TodoWrite":
            guard case .array(let todos)? = call.input["todos"] else { return nil }
            items = todos.enumerated().compactMap { index, todo in
                todo["content"]?.string.map { TodoItem(id: String(index + 1), title: $0, status: Self.status(todo["status"]) ?? .pending) }
            }
        case "TaskCreate":
            guard let created = output.firstMatch(of: /Task #(\S+) created/), let subject = call.input["subject"]?.string else { return nil }
            items.append(TodoItem(id: String(created.1), title: subject))
        default:
            guard let task = call.input["taskId"].map({ $0.string ?? $0.compactText }),
                  let index = items.firstIndex(where: { $0.id == task }) else { return nil }
            if call.input["status"]?.string == "deleted" {
                items.remove(at: index)
            } else {
                if let status = Self.status(call.input["status"]) { items[index].status = status }
                if let subject = call.input["subject"]?.string { items[index].title = subject }
            }
        }
        return items
    }

    private static func status(_ value: JSONValue?) -> TodoItem.Status? {
        switch value?.string {
        case "pending": .pending
        case "in_progress": .inProgress
        case "completed": .completed
        default: nil
        }
    }
}
