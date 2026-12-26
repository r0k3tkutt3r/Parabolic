import Foundation
import ParabolicKit

/// Trees for previews: every status, model family and kind of dot.
enum AgentTreeSamples {
    private static func agent(_ name: String, _ model: String, _ harness: HarnessKind, _ status: AgentTreeNode.Status,
                              _ text: String, _ children: [AgentTreeNode] = []) -> AgentTreeNode {
        AgentTreeNode(id: .agent(id(name)), name: name, model: model, harness: harness, status: status, statusText: text, children: children)
    }

    private static func subagent(_ title: String, of owner: String, _ model: String?, _ status: AgentTreeNode.Status, _ text: String,
                                 _ children: [AgentTreeNode] = []) -> AgentTreeNode {
        AgentTreeNode(id: .subagent(owner: id(owner), call: title), name: title, model: model, harness: .claude, status: status,
                      statusText: text, children: children)
    }

    private static let ids = Dictionary(uniqueKeysWithValues: ["Orchestrator", "Parser", "Layout", "Reviewer", "Docs", "Release", "Notes"]
        .map { ($0, AgentID()) })
    private static func id(_ name: String) -> AgentID { ids[name]! }

    /// Five layers, uneven branches.
    static let deep = AgentTree(root: agent("Orchestrator", "claude-opus-5-6", .claude, .working, "Running a subagent…", [
        agent("Parser", "sonnet", .claude, .working, "Editing…", [
            agent("Reviewer", "gpt-6.3-astra", .codex, .awaiting, "Needs permission", [
                agent("Docs", "gpt-5.6-luna", .codex, .finished, "Finished"),
            ]),
            subagent("Find every caller of parseEvent", of: "Parser", "claude-haiku-5-5", .working, "Working…", [
                subagent("Read the fixtures", of: "Parser", "claude-haiku-5-5", .finished, "Finished", [
                    subagent("Count the lines", of: "Parser", nil, .working, "Working…"),
                ]),
            ]),
            AgentTreeNode(id: .earlier(owner: id("Parser"), parent: nil), name: "+4", model: nil, harness: .claude, status: .finished,
                          statusText: "4 earlier subagents"),
        ]),
        agent("Layout", "gpt-6.2-sol", .codex, .failed, "Error: the build failed"),
    ]), project: "Parabolic")

    static let small = AgentTree(root: agent("Release", "claude-fable-5-2", .claude, .idle, "Ready", [
        agent("Notes", "some-new-model", .claude, .idle, "Stopped"),
    ]), project: "website")

    static let all = [deep, small]

    /// Down a line, up a line, and between two dots with no line.
    static let pulses = [
        AgentTreePulse(from: .agent(id("Orchestrator")), to: .agent(id("Parser"))),
        AgentTreePulse(from: .agent(id("Docs")), to: .agent(id("Reviewer"))),
        AgentTreePulse(from: .agent(id("Layout")), to: .agent(id("Docs"))),
    ]
}
