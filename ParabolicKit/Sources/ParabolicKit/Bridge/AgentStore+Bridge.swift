import Foundation

extension AgentStore {
    /// Starts the bridge. Agents whose harness starts after this can reach it; `shim` is the
    /// `parabolic-mcp` executable they launch.
    public func openBridge(shim: URL) throws {
        let server = try BridgeServer(path: root.appending(path: "bridge.sock").path,
                                      tools: { [weak self] in await self?.offeredTools ?? [] }) { [weak self] caller, tool, arguments, origin async throws(BridgeError) in
            let call = try BridgeCall(tool: tool, arguments: arguments)
            guard let self else { throw BridgeError("Parabolic is quitting.") }
            return try await self.perform(call, for: caller, from: origin)
        }
        bridge = (server, shim)
        // Only now, so the agents these start can reach the bridge.
        releaseInboxes()
    }

    func bridgeAccess(for agent: AgentRecord) -> BridgeAccess? {
        bridge.map { BridgeAccess(shim: $0.shim.path, socket: $0.server.path, agent: agent.id, agentName: agent.name, tools: offeredTools) }
    }

    private var mayAgentsRename: Bool { letsAgentsRename?() ?? true }
    private var offeredTools: [BridgeTool] { BridgeTool.allCases.filter { tool in
        switch tool {
        case .renameSession: mayAgentsRename
        case .readyToCompact: compactionLimit != nil
        default: true
        }
    } }

    /// Does what an agent asked and returns what to tell it.
    func perform(_ call: BridgeCall, for callerID: AgentID, from origin: BridgeCallOrigin = BridgeCallOrigin()) async throws(BridgeError) -> String {
        guard let caller = session(callerID) else { throw BridgeError("This agent is no longer in Parabolic.") }
        switch call {
        case .listAgents:
            return JSONValue.array(sessions.map { describe($0, isCaller: $0 === caller) }).compactText
        case .sendMessage(let to, let text):
            let target = try agent(named: to)
            guard target !== caller else { throw BridgeError("\"\(to)\" is you.") }
            guard mayPass(from: caller, to: target) else {
                throw BridgeError("Not sent: agents have passed this on as many times in a row as the user allows. "
                    + "End your turn, and say what is left to do.")
            }
            try await caller.askToMessage(target, text)
            guard session(target.id) != nil else { throw BridgeError("\(target.record.name) is no longer in Parabolic.") }
            return deliver(text, to: target, from: caller)
                ? "Delivered to \(target.record.name)."
                : "\(target.record.name) is busy and gets this when its turn ends."
        case .readTranscript(let name, let last):
            let target = try agent(named: name)
            let messages = target.transcript.items.compactMap { if case .assistant(_, let text, false) = $0 { text } else { nil } }
            return messages.isEmpty ? "\(target.record.name) hasn't written anything yet."
                : messages.suffix(last).joined(separator: "\n\n---\n\n")
        case .openAgent(let name):
            let target = try name.map { name throws(BridgeError) in try agent(named: name) } ?? caller
            try open(.agent(target.id), for: caller)
            return "\(target.record.name) is open in a pane."
        case .openDiff(let name):
            let target = try name.map { name throws(BridgeError) in try agent(named: name) } ?? caller
            let folder = target.folder
            try open(.diff(folder: folder), for: caller)
            return "The uncommitted changes in \(folder.path) are open in a pane."
        case .browse(let action):
            guard let browse else { throw BridgeError("Browsers aren't available.") }
            return try await browse(caller.id, action)
        case .spawnAgent(let harness, let model, let effort, let folder, let prompt):
            return try await spawn(harness, model: model, effort: effort, folder: folder, prompt: prompt, for: caller)
        case .renameSession(let name):
            return try rename(caller, to: name)
        case .readyToCompact(let notes):
            guard await caller.isOwnCall(origin) else { throw BridgeError(SmartCompact.subagentRefusal) }
            return caller.mark(notes)
        }
    }

    private static let longestAgentName = 40

    /// Names an agent as it asked, or as near to that as keeps every agent's name its own.
    private func rename(_ caller: AgentSession, to asked: String) throws(BridgeError) -> String {
        guard mayAgentsRename else {
            throw BridgeError("The user doesn't let agents name their conversations, so this one stays \"\(caller.record.name)\".")
        }
        guard caller.record.nameSource != .user else {
            return "The user named this agent \"\(caller.record.name)\", so it keeps that name."
        }
        let line = asked.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let wanted = line.prefix(Self.longestAgentName).trimmingCharacters(in: .whitespaces)
        // An earlier name counts too: taking it would take the messages still sent to it.
        let others = sessions.filter { $0 !== caller }.flatMap { [$0.record.name] + ($0.record.earlierNames ?? []) }
        var name = wanted, number = 1
        while others.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            number += 1
            name = "\(wanted) \(number)"
        }
        caller.rename(name, by: .agent)
        return "This conversation is now named \"\(name)\"."
    }

    private func spawn(_ harness: HarnessKind, model: String?, effort: String, folder: String?, prompt: String,
                       for caller: AgentSession) async throws(BridgeError) -> String {
        let place = folder.map {
            URL(filePath: ($0 as NSString).expandingTildeInPath, directoryHint: .isDirectory, relativeTo: caller.folder).standardizedFileURL
        } ?? caller.folder
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: place.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BridgeError("There is no folder at \(place.path).")
        }
        let options = await modelOptions(harness)
        if let model, !options.isEmpty, !options.contains(where: { $0.id == model }) {
            throw BridgeError("\(harness.displayName) has no model \"\(model)\". It has \(options.map(\.id).joined(separator: ", ")).")
        }
        guard let chosen = model ?? preferredModel?(harness) ?? (options.first(where: \.isDefault) ?? options.first)?.id else {
            throw BridgeError("Couldn't load \(harness.displayName)'s models, so there is none to start on.")
        }
        // nil when the model isn't listed, so its levels aren't known.
        let levels = options.first { $0.id == chosen }?.efforts
        let takesEffort = levels?.isEmpty != true
        if let levels, takesEffort, !levels.contains(effort) {
            throw BridgeError("\(chosen) has no effort level \"\(effort)\". It has \(levels.joined(separator: ", ")).")
        }
        // The caller's own mode, so an agent can't get around "Ask first" by starting one that doesn't.
        let agent = createAgent(harness: harness, model: chosen, folder: place, permissionMode: caller.permissionMode,
                                startedBy: caller.id)
        if takesEffort { agent.setEffort(effort) }
        deliver(prompt, to: agent, from: caller)
        let started = "Started \(agent.record.name) (id \(agent.id)) on \(chosen)"
            + (takesEffort ? " at \(effort) effort" : ", which has no effort levels,") + " in \(place.path)."
        do throws(BridgeError) { try open(.agent(agent.id), for: caller) } catch {
            return "\(started) It's in the sidebar: \(error.description)"
        }
        return started
    }

    private func open(_ content: PaneLayout.Content, for caller: AgentSession) throws(BridgeError) {
        var refusal: PaneLayout.Refusal?
        arrange { refusal = $0.open(content, beside: caller.id, in: paneRoom) }
        switch refusal {
        case .paneLimit: throw BridgeError("All \(PaneLayout.maxPanes) panes are in use, so the user has to close one first.")
        case .noRoom: throw BridgeError("The window has no room for another pane, so the user has to make it bigger or close one first.")
        case nil: break
        }
    }

    private func agent(named name: String) throws(BridgeError) -> AgentSession {
        if let exact = sessions.first(where: { $0.id.description == name.lowercased() }) { return exact }
        func isName(_ other: String) -> Bool { other.caseInsensitiveCompare(name) == .orderedSame }
        var matches = sessions.filter { isName($0.record.name) }
        if matches.isEmpty { matches = sessions.filter { $0.record.earlierNames?.contains(where: isName) == true } }
        if matches.count == 1 { return matches[0] }
        throw BridgeError(matches.isEmpty ? "No agent is named \"\(name)\". list_agents shows them all."
            : "\(matches.count) agents are named \"\(name)\". Use an id from list_agents.")
    }

    private func describe(_ session: AgentSession, isCaller: Bool) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(session.id.description), "name": .string(session.record.name),
            "harness": .string(session.record.harness.rawValue), "model": .string(session.record.model),
            "status": .string(session.status.rawValue), "folder": .string(session.folder.path),
        ]
        if isCaller { fields["is_you"] = .bool(true) }
        return .object(fields)
    }

    /// Counts as a pass, as a chain does, so a circle that agents close with messages of their own counts too.
    @discardableResult
    private func deliver(_ text: String, to target: AgentSession, from sender: AgentSession) -> Bool {
        deliver(AgentMessage(text: "[from \(sender.record.name)]: \(text)", hops: sender.hops + 1, sender: sender.id),
                to: target, from: sender.id)
    }
}
