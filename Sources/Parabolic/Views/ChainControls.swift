import SwiftUI
import ParabolicKit

/// Picks the agents that receive every turn this one finishes.
struct SendOutputMenu: View {
    let agent: AgentID
    @Environment(AgentStore.self) private var store

    var body: some View {
        let isAlone = store.sessions.count < 2
        Menu("Send Output To…", systemImage: "arrowshape.turn.up.right") {
            Section("Send output to…") { ChainTargets(agent: agent, store: store) }
        }
        .menuIndicator(.hidden)
        .disabled(isAlone)
        .help(isAlone ? "Add another agent to send this one's output to" : "Send this agent's output to another agent")
    }
}

/// Every other agent, checked if this one's output goes there. Takes the store because the menu bar
/// has no environment.
struct ChainTargets: View {
    let agent: AgentID
    let store: AgentStore

    var body: some View {
        let targets = Set(store.chains.filter { $0.source == agent }.map(\.target))
        ForEach(store.sessions.filter { $0.id != agent }) { other in
            Toggle(isOn: Binding(get: { targets.contains(other.id) },
                                 set: { $0 ? store.chain(agent, to: other.id) : store.unchain(agent, from: other.id) })) {
                Text(other.record.name)
                Text(store.folder(of: .agent(other.id))?.lastPathComponent ?? "")
            }
        }
    }
}

/// The agents on the other end of this one's chains: first where its input comes from, then where
/// its output goes.
struct ChainChips: View {
    let agent: AgentID
    /// Off, a chip is only its arrow, with the name in its help.
    var showsNames = true
    @Environment(AgentStore.self) private var store

    var body: some View {
        let sources = store.chains.filter { $0.target == agent }
        let targets = store.chains.filter { $0.source == agent }
        if !sources.isEmpty {
            ChainChip(chains: sources, other: \.source, symbol: "arrow.down.left", relation: "Gets output from", showsNames: showsNames)
        }
        if !targets.isEmpty {
            ChainChip(chains: targets, other: \.target, symbol: "arrow.up.right", relation: "Sends output to", showsNames: showsNames)
        }
    }
}

private struct ChainChip: View {
    let chains: [Chain]
    let other: KeyPath<Chain, AgentID>
    let symbol: String
    let relation: String
    let showsNames: Bool
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        let names = chains.map(name)
        Menu {
            Section(relation) {
                ForEach(chains, id: \.self) { chain in
                    Menu(name(chain)) {
                        Button("Show Agent") { store.arrange { $0.show(chain[keyPath: other]) } }
                        Button("Stop Sending Output") { store.unchain(chain.source, from: chain.target) }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: symbol).imageScale(.small)
                if showsNames { Text(names.count == 1 ? names[0] : "\(names.count) agents").lineLimit(1) }
            }
            .font(type.caption.weight(.medium))
            .foregroundStyle(theme[.accent])
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(theme[.accent].opacity(0.14), in: .capsule)
            .contentShape(.capsule)
            .accessibilityElement(children: .combine)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("\(relation) \(names.formatted())")
        .accessibilityLabel("\(relation) \(names.formatted())")
    }

    private func name(_ chain: Chain) -> String { store.session(chain[keyPath: other])?.record.name ?? "" }
}
