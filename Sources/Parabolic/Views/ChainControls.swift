import SwiftUI
import AppKit
import ParabolicKit

/// Every other agent, checked if this one's output goes there. Takes the store because the menu bar
/// has no environment.
struct ChainTargets: View {
    let agent: AgentID
    let store: AgentStore

    var body: some View {
        let targets = Set(store.chains.filter { $0.source == agent }.map(\.target))
        let projects = store.projectLabels
        ForEach(store.sessions.filter { $0.id != agent }) { other in
            Toggle(isOn: Binding(get: { targets.contains(other.id) },
                                 set: { $0 ? confirm(sendingTo: other.id) : store.unchain(agent, from: other.id) })) {
                Text(other.record.name)
                Text(projects[other.id] ?? "")
            }
        }
    }

    /// An AppKit alert, because a menu item, in the menu bar or a panel, has no view to present from.
    private func confirm(sendingTo target: AgentID) {
        guard let confirmation = store.forwardingConfirmation(from: agent, to: target) else { return }
        // Once the menu that asked has closed.
        Task {
            let alert = NSAlert()
            alert.messageText = confirmation.title
            alert.informativeText = confirmation.message
            // Return must not turn it on by accident.
            alert.addButton(withTitle: "Send Output").keyEquivalent = ""
            alert.addButton(withTitle: "Cancel")
            let response = if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                await alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
            if response == .alertFirstButtonReturn { store.chain(agent, to: target) }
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
        let loops = Set(targets.compactMap(store.loop))
        if !sources.isEmpty {
            ChainChip(chains: sources, other: \.source, symbol: "arrow.down.left", relation: "Gets output from",
                      scope: "after every turn they finish", showsNames: showsNames,
                      // The chip beside it says the same.
                      showsPasses: loops.isEmpty)
        }
        if !targets.isEmpty {
            ChainChip(chains: targets, other: \.target, symbol: "arrow.up.right", relation: "Sends output to",
                      scope: "after every turn it finishes", showsNames: showsNames)
        }
    }
}

private struct ChainChip: View {
    let chains: [Chain]
    let other: KeyPath<Chain, AgentID>
    let symbol: String
    let relation: String
    /// When output moves, for the help.
    let scope: String
    let showsNames: Bool
    var showsPasses = true
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        let names = chains.map(name)
        let loops = Set(chains.compactMap(store.loop))
        let passes = showsPasses ? loops.map(\.passes).max() ?? 0 : 0
        let count = "\(passes) \(passes == 1 ? "pass" : "passes")"
        Menu {
            if !loops.isEmpty {
                Button("Stop Loop", systemImage: "stop.circle") { loops.forEach(store.stop) }
            }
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
                if passes > 0 { Text(showsNames ? count : "\(passes)").monospacedDigit().lineLimit(1) }
            }
            .font(chrome.caption.weight(.medium))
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
        .help("\(relation) \(names.formatted()) \(scope).\(passes > 0 ? " \(count) since your last message." : "") Open this to stop.")
        .accessibilityLabel("\(relation) \(names.formatted())\(passes > 0 ? ", \(count)" : "")")
    }

    private func name(_ chain: Chain) -> String { store.session(chain[keyPath: other])?.record.name ?? "" }
}
