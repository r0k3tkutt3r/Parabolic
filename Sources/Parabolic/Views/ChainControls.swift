import SwiftUI
import AppKit
import ParabolicKit

/// Every other agent, checked if this one's output goes there. Takes the store because the menu bar
/// has no environment.
struct ChainTargets: View {
    let agent: AgentID
    let store: AgentStore

    var body: some View {
        let targets = Set(store.chains.filter { $0.source == agent && $0.repeats }.map(\.target))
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
/// its output goes. Starts, which run once, have chips of their own.
struct ChainChips: View {
    let agent: AgentID
    /// Off, a chip is only its symbol, with the name in its help.
    var showsNames = true
    @Environment(AgentStore.self) private var store

    var body: some View {
        let sources = store.chains.filter { $0.target == agent }
        let targets = store.chains.filter { $0.source == agent }
        let loops = Set(targets.compactMap(store.loop))
        chainChip(sources, other: \.source, symbol: "arrow.down.left", relation: "Gets output from",
                  scope: "after every turn they finish",
                  // The chip beside it says the same.
                  showsPasses: loops.isEmpty)
        startChip(sources, other: \.source, word: "After") { "Starts once, when \($0) next finishes a turn." }
        chainChip(targets, other: \.target, symbol: "arrow.up.right", relation: "Sends output to",
                  scope: "after every turn it finishes")
        startChip(targets, other: \.target, word: "Then") { "Starts \($0) once, when this agent next finishes a turn." }
    }

    @ViewBuilder private func chainChip(_ chains: [Chain], other: KeyPath<Chain, AgentID>, symbol: String, relation: String,
                                        scope: String, showsPasses: Bool = true) -> some View {
        let chains = chains.filter(\.repeats)
        if !chains.isEmpty {
            ChainChip(chains: chains, other: other, symbol: symbol, relation: relation, scope: scope,
                      showsNames: showsNames, showsPasses: showsPasses)
        }
    }

    @ViewBuilder private func startChip(_ chains: [Chain], other: KeyPath<Chain, AgentID>, word: String,
                                        explain: @escaping (String) -> String) -> some View {
        let starts = chains.filter { !$0.repeats }
        if !starts.isEmpty { StartChip(starts: starts, other: other, word: word, explain: explain, showsNames: showsNames) }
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
    let showsPasses: Bool
    @Environment(AgentStore.self) private var store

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
            ChipLabel(symbol: symbol) {
                if showsNames { Text(names.count == 1 ? names[0] : "\(names.count) agents").lineLimit(1) }
                if passes > 0 { Text(showsNames ? count : "\(passes)").monospacedDigit().lineLimit(1) }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("\(relation) \(names.formatted()) \(scope).\(passes > 0 ? " \(count) since your last message." : "") Open this to stop.")
        .accessibilityLabel("\(relation) \(names.formatted())\(passes > 0 ? ", \(count)" : "")")
    }

    private func name(_ chain: Chain) -> String { store.session(chain[keyPath: other])?.record.name ?? "" }
}

/// Starts that are set but haven't run.
private struct StartChip: View {
    let starts: [Chain]
    let other: KeyPath<Chain, AgentID>
    /// What comes before the other agent's name.
    let word: String
    /// Says when it runs, given the names.
    let explain: (String) -> String
    let showsNames: Bool
    @Environment(AgentStore.self) private var store
    @Environment(\.requestStart) private var requestStart

    var body: some View {
        let names = starts.map(name)
        Menu {
            if starts.count == 1 {
                actions(starts[0])
            } else {
                ForEach(starts, id: \.self) { start in Menu(name(start)) { actions(start) } }
            }
        } label: {
            ChipLabel(symbol: "clock") {
                if showsNames { Text("\(word) \(names.count == 1 ? names[0] : "\(names.count) agents")").lineLimit(1) }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("\(explain(names.formatted())) Open this to edit it, start now or cancel.")
        .accessibilityLabel("\(word) \(names.formatted())")
        .accessibilityHint(explain(names.formatted()))
    }

    @ViewBuilder private func actions(_ start: Chain) -> some View {
        Button("Edit…") { requestStart(after: start.source, editing: start) }
        Button("Start Now") { store.startNow(start) }
        Divider()
        Button("Cancel") { store.unchain(start.source, from: start.target) }
    }

    private func name(_ start: Chain) -> String { store.session(start[keyPath: other])?.record.name ?? "" }
}

private struct ChipLabel<Words: View>: View {
    let symbol: String
    @ViewBuilder let words: Words
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).imageScale(.small)
            words
        }
        .font(chrome.caption.weight(.medium))
        .foregroundStyle(theme[.accent])
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(theme[.accent].opacity(0.14), in: .capsule)
        .contentShape(.capsule)
        .accessibilityElement(children: .combine)
    }
}

/// What the window's When This Finishes sheet is open for.
struct StartRequest: Identifiable {
    let id = UUID()
    let source: AgentID
    /// The start to change; nil sets a new one.
    var editing: Chain?
}

/// How anything that shows an agent asks the window to open the sheet.
struct StartRequestAction {
    var action: @MainActor (StartRequest) -> Void = { _ in }
    @MainActor func callAsFunction(after source: AgentID, editing: Chain? = nil) {
        action(StartRequest(source: source, editing: editing))
    }
}

extension EnvironmentValues {
    @Entry var requestStart = StartRequestAction()
}

/// The Agent menu's way to the same sheet.
struct StartWhenFinishedAction: Equatable {
    let perform: @MainActor (AgentID) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension FocusedValues {
    @Entry var startWhenFinished: StartWhenFinishedAction?
}

/// Picks who starts when an agent finishes, and what they are told.
struct StartSheet: View {
    let request: StartRequest
    let store: AgentStore
    let settings: AppSettings
    /// nil is a new agent.
    @State private var receiver: AgentID?
    @State private var harness: HarnessKind
    /// nil is the model a new chat would start on.
    @State private var pickedModel: String?
    @State private var folder: URL
    @State private var prompt: String
    @State private var includesFinalMessage: Bool
    @FocusState private var isPromptFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    init(request: StartRequest, store: AgentStore, settings: AppSettings) {
        self.request = request
        self.store = store
        self.settings = settings
        let source = store.session(request.source)
        let others = store.sessions.filter { $0.id != request.source }
        let neighbor = others.first { $0.record.workspaceID == source?.record.workspaceID }
        _receiver = State(initialValue: request.editing?.target ?? (neighbor ?? others.first)?.id)
        _harness = State(initialValue: settings.defaultHarness)
        _folder = State(initialValue: source?.folder ?? .homeDirectory)
        _prompt = State(initialValue: request.editing?.prompt ?? "")
        _includesFinalMessage = State(initialValue: request.editing?.includesFinalMessage ?? true)
    }

    private var sourceName: String { store.session(request.source)?.record.name ?? "" }

    private var draft: StartDraft {
        StartDraft(source: request.source,
                   target: receiver.map(StartDraft.Target.agent)
                       ?? .new(harness, model: model, folder: folder, mode: settings.defaultMode(for: harness)),
                   prompt: prompt, includesFinalMessage: includesFinalMessage, editing: request.editing)
    }

    /// What keeps a new agent from being created.
    private var blocker: NewChatBlocker? {
        guard receiver == nil else { return nil }
        let exists = NewChatPicks.isFolder(folder)
        return NewChatReadiness(folder: exists ? folder : nil, lostFolder: exists ? nil : folder, harness: harness,
                                models: ModelCatalog.shared.availability(for: harness), model: model).blocker
    }

    var body: some View {
        let draft = draft, blocker = blocker, notes = store.notes(on: draft)
        VStack(alignment: .leading, spacing: 16) {
            Text("When \(sourceName) Finishes")
                .font(chrome.resultTitle)
                .accessibilityAddTraits(.isHeader)
            Form {
                receiverPicker
                if receiver == nil { newAgentFields }
                TextField("With this prompt:", text: $prompt, prompt: Text("What it should do"), axis: .vertical)
                    .lineLimit(4...10)
                    .focused($isPromptFocused)
                Toggle("Include its final message", isOn: $includesFinalMessage)
                    .help("Adds it after the prompt, under “Output from \(sourceName):”")
            }
            VStack(alignment: .leading, spacing: 6) {
                if let blocker { warning(blocker.reason) }
                ForEach(notes?.warnings ?? [], id: \.self, content: warning)
                if let notes { Text(notes.timing).foregroundStyle(theme[.textSecondary]) }
            }
            .font(chrome.status)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Set") {
                    store.setStart(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.isComplete || blocker != nil || notes == nil)
            }
        }
        .foregroundStyle(theme[.textPrimary])
        .padding(20)
        .frame(width: 480)
        .background(theme[.surface])
        .onAppear { isPromptFocused = true }
        .onChange(of: harness, initial: true) {
            pickedModel = nil
            ModelCatalog.shared.reload(harness)
        }
    }

    private var receiverPicker: some View {
        let projects = store.projectLabels
        return Picker("Then start:", selection: $receiver) {
            ForEach(store.sessions.filter { $0.id != request.source }) { other in
                Text("\(other.record.name) (\(projects[other.id] ?? ""))").tag(AgentID?.some(other.id))
            }
            Divider()
            Text("New Agent…").tag(AgentID?.none)
        }
    }

    @ViewBuilder private var newAgentFields: some View {
        Picker("Harness:", selection: $harness) {
            ForEach(HarnessKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        Picker("Model:", selection: Binding(get: { model }, set: { pickedModel = $0 })) {
            ForEach(models.filter { !$0.isOverflow }) { Text($0.displayName).tag($0.id) }
            let more = models.filter(\.isOverflow)
            if !more.isEmpty {
                Section("More models") { ForEach(more) { Text($0.displayName).tag($0.id) } }
            }
        }
        LabeledContent("Folder:") {
            HStack {
                Text((folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path(percentEncoded: false))
                Button("Choose…", action: chooseFolder)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.approvalTint])
        }
    }

    private var model: String {
        let listed = ModelCatalog.shared.options(for: harness)
        return pickedModel ?? settings.defaultModel(for: harness) ?? (listed.first(where: \.isDefault) ?? listed.first)?.id ?? ""
    }

    /// With the chosen one among them, which Settings may have by a name the list lacks.
    private var models: [ModelOption] {
        let listed = ModelCatalog.shared.options(for: harness)
        return model.isEmpty || listed.contains { $0.id == model } ? listed : [ModelOption(id: model, displayName: model)] + listed
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        panel.message = "Choose the folder the agent works in."
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }
}
