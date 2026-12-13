import SwiftUI
import AppKit
import ParabolicKit

struct NewAgentSheet: View {
    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    var initialFolder: URL?
    let onCreate: (AgentID) -> Void

    private static let firstHarness = HarnessKind.allCases[0]

    @State private var harness = Self.firstHarness
    @State private var model = ""
    @State private var folder: URL?
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker("Agent", selection: $harness) {
                    ForEach(HarnessKind.allCases, id: \.self) { kind in
                        Label(kind.displayName, systemImage: kind.symbol).tag(kind)
                    }
                }
                .pickerStyle(.radioGroup)

                if models.isEmpty {
                    TextField("Model", text: $model, prompt: Text("Model name"))
                } else {
                    Picker("Model", selection: $model) {
                        ForEach(modelOptions, id: \.self) { Text($0).tag($0) }
                    }
                }

                LabeledContent("Folder") {
                    HStack {
                        Picker("Folder", selection: $folder) {
                            if folder == nil { Text("None").tag(URL?.none) }
                            ForEach(folderOptions, id: \.self) { url in
                                Text(label(for: url)).tag(Optional(url))
                            }
                        }
                        .labelsHidden()
                        Button("Choose…", action: chooseFolder)
                    }
                }

                TextField("Name", text: $name, prompt: Text("Optional"))
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(folder == nil || model.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
        .onAppear {
            harness = settings.defaultHarness
            model = defaultModel
            folder = initialFolder ?? settings.defaultFolder ?? store.workspaces.last?.folder
        }
        .onChange(of: harness) { model = defaultModel }
    }

    /// The harness's models, plus a default from Settings it hasn't listed.
    private var modelOptions: [String] {
        models.contains(model) || model.isEmpty ? models : [model] + models
    }

    private var defaultModel: String { settings.defaultModel(for: harness) ?? models.first ?? "" }

    /// Empty until a harness reports its models; the sheet then takes a typed name.
    private var models: [String] { AgentStore.models(for: harness) }

    /// Recent workspace folders, newest first, plus a folder picked from the panel.
    private var folderOptions: [URL] {
        var urls = store.workspaces.reversed().map(\.folder)
        if let folder, !urls.contains(folder) { urls.insert(folder, at: 0) }
        return urls
    }

    private func label(for url: URL) -> String {
        let path = (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return "\(url.lastPathComponent)  ·  \(path)"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder the agent works in."
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    private func create() {
        guard let folder else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let session = store.createAgent(harness: harness, model: model.trimmingCharacters(in: .whitespaces),
                                        folder: folder,
                                        name: trimmed.isEmpty ? nil : trimmed)
        onCreate(session.id)
        dismiss()
    }
}
