import Foundation

extension AgentStore {
    private var hidesFinished: Bool { hidesFinishedWorkers?() ?? true }

    private func workers(of id: AgentID) -> [AgentSession] {
        sessions.filter { $0.record.parent == id && $0.record.isWorker == true }
    }

    /// A worker with no work left, its own workers' included, and nothing for the user to decide or put right.
    func isDone(_ session: AgentSession) -> Bool { isDone(session, under: []) }

    private func isDone(_ session: AgentSession, under above: Set<AgentID>) -> Bool {
        let record = session.record
        guard record.isWorker == true, case .finished = session.displayState(), !session.transcript.hasRunningSubagent,
              record.inbox == nil, record.wait == nil, record.compaction == nil, !session.transcript.hasOpenPlan,
              !chains.contains(where: { $0.source == session.id || $0.target == session.id }) else { return false }
        // A hand-edited file can hold a circle, which the walk must come out of.
        let above = above.union([session.id])
        return workers(of: session.id).allSatisfy { above.contains($0.id) || isDone($0, under: above) }
    }

    /// Whether the sidebar leaves the chat out. Asked on every redraw, so what reads the transcript comes last.
    func isHidden(_ session: AgentSession) -> Bool {
        hidesFinished && !layout.panes.contains { $0.content.agent == session.id }
            && !drafts.box(for: .agent(session.id)).hasInput && isDone(session)
    }

    /// The hidden workers that go when these agents do. One still listed stays, and so do those under it.
    func hiddenWorkers(under removed: [AgentSession]) -> [AgentSession] {
        var seen = Set(removed.map(\.id)), found: [AgentSession] = [], next = removed
        while let agent = next.popLast() {
            let hidden = workers(of: agent.id).filter { isHidden($0) && seen.insert($0.id).inserted }
            found += hidden
            next += hidden
        }
        return found
    }

    /// Closes the agent's pane in a moment, if it's done by then: a message may be about to give it more work.
    func closePaneOnceDone(_ id: AgentID) {
        Task { [weak self, finishedPaneDelay] in
            try? await Task.sleep(for: finishedPaneDelay)
            self?.closePanesOfDone(from: id)
        }
    }

    /// Goes on to the agents above, which may have been waiting only for this one.
    private func closePanesOfDone(from id: AgentID) {
        guard hidesFinished else { return }
        var seen: Set<AgentID> = []
        var next = session(id)
        while let worker = next, seen.insert(worker.id).inserted, isDone(worker) {
            closeUnusedPane(of: worker.id)
            next = worker.record.parent.flatMap(session)
        }
    }

    /// Leaves it to the user while they're in it, have typed in it, or have the agent's terminal or browser open.
    private func closeUnusedPane(of id: AgentID) {
        let panes = layout.panes.filter { $0.content.agent == id }
        guard panes.allSatisfy({ $0.agent == id && $0.id != layout.focusedID }),
              !drafts.box(for: .agent(id)).hasInput else { return }
        arrange { layout in panes.forEach { layout.close($0.id) } }
    }
}

extension Transcript {
    /// The last turn ended on a plan the user hasn't replied to. Codex proposes them so, and then waits for nothing.
    fileprivate var hasOpenPlan: Bool {
        for item in items.reversed() {
            switch item {
            case .user: return false
            case .plan(let card) where card.state == .pending: return true
            default: continue
            }
        }
        return false
    }
}
