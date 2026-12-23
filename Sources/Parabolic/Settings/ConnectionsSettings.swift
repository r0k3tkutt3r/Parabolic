import SwiftUI
import AppKit
import ParabolicKit

/// Which list and project the page shows. A composer sets them on its way to the Settings window.
enum ConnectionsRoute {
    static let tabKey = "connectionsTab"
    static let projectKey = "connectionsProject"

    static func set(_ tab: ConnectionsTab, project: URL?) {
        let defaults = UserDefaults.standard
        defaults.set(SettingsPage.connections.rawValue, forKey: "settingsPage")
        defaults.set(tab.rawValue, forKey: tabKey)
        if let project { defaults.set(project.path, forKey: projectKey) }
    }
}

struct ConnectionsSettings: View {
    @AppStorage(ConnectionsRoute.tabKey) private var tab = ConnectionsTab.servers
    @AppStorage(ConnectionsRoute.projectKey) private var projectPath = ""
    @Environment(AgentStore.self) private var store
    @Environment(\.settingReveal) private var reveal
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    /// The workspaces' folders, newest first, after the one the page was opened for.
    private var projects: [URL] {
        let focused = store.layout.focusedAgent.flatMap { store.session($0) }?.folder
        let chosen = projectPath.isEmpty ? nil : URL(filePath: projectPath, directoryHint: .isDirectory)
        var seen: Set<String> = []
        let all = [chosen, focused].compactMap(\.self) + store.workspaces.reversed().map(\.folder)
        let found = all.filter { NewChatPicks.isFolder($0) && seen.insert($0.standardizedFileURL.path).inserted }
        return found.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : found
    }

    var body: some View {
        let projects = projects
        let project = projects[0]
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Picker("Show", selection: $tab) {
                    ForEach(ConnectionsTab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                projectMenu(projects, chosen: project)
            }
            .padding(.top, 14)
            ConnectionsList(project: project, tab: tab)
                // A new folder starts over, so a slow answer about the old one can't land here.
                .id(project.standardizedFileURL.path)
        }
        .onAppear {
            // Kept, so focusing another agent doesn't move the page.
            projectPath = project.path
            showRevealed()
        }
        .onChange(of: reveal) { showRevealed() }
    }

    private func showRevealed() {
        switch reveal?.target {
        case .setting(.mcpServers): tab = .servers
        case .setting(.plugins): tab = .plugins
        default: break
        }
    }

    private func projectMenu(_ projects: [URL], chosen: URL) -> some View {
        let labels = ProjectLabel.labels(for: projects)
        return Menu {
            ForEach(projects, id: \.self) { url in
                Toggle(labels[url] ?? url.lastPathComponent, isOn: Binding(get: { url == chosen },
                                                                          set: { _ in projectPath = url.path }))
            }
            Divider()
            Button("Choose Folder…", action: chooseFolder)
        } label: {
            Label(labels[chosen] ?? chosen.lastPathComponent, systemImage: "folder")
        }
        .fixedSize()
        .help(chosen.path)
        .accessibilityLabel("Project: \(labels[chosen] ?? chosen.lastPathComponent)")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the project whose servers and plugins to show."
        if panel.runModal() == .OK, let url = panel.url { projectPath = url.path }
    }
}

/// What the sheet is adding, or giving new values.
private struct ServerSheetRequest: Identifiable {
    let id = UUID()
    var form = ServerForm()
    var replacing: Connection?
}

private struct PluginInstall: Identifiable {
    let id = UUID()
    let plugin: ConnectionPlugin
    var contents: PluginContents?
    var command: PluginCommand?
}

private struct ConnectionsList: View {
    let project: URL
    let tab: ConnectionsTab
    @State private var model: ConnectionsModel?
    @State private var open: String?
    @State private var query = ""
    @State private var sheet: ServerSheetRequest?
    @State private var removing: Connection?
    @State private var installing: PluginInstall?
    @State private var uninstalling: ConnectionPlugin?
    @State private var signingIn = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        SettingsScroll {
            if let model {
                switch tab {
                case .servers: servers(model)
                case .plugins: plugins(model)
                }
            }
        }
        .onChange(of: tab, initial: true) { load() }
        .sheet(item: $sheet) { request in
            if let model { ServerSheet(model: model, request: request) }
        }
        .sheet(item: $installing) { install in
            if let model { InstallSheet(model: model, install: install) }
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: presented($removing), presenting: removing) { server in
            Button("Remove", role: .destructive) { Task { await model?.remove(server) } }
        } message: { Text($0.removalWarning) }
        .confirmationDialog("Uninstall \(uninstalling?.name ?? "")?", isPresented: presented($uninstalling), presenting: uninstalling) { plugin in
            Button("Uninstall", role: .destructive) { Task { await model?.uninstall(plugin) } }
        } message: { plugin in
            Text("\(plugin.name) is removed from \(plugin.harness.displayName)'s \(plugin.scope.label.lowercased()) scope.")
        }
    }

    /// Listing starts the configured servers, so it happens when a list is first shown. Not a view
    /// task, which switching lists would cancel halfway.
    private func load() {
        let model = self.model ?? ConnectionsModel(project: project)
        self.model = model
        Task {
            switch tab {
            case .servers where model.servers.isEmpty: await model.loadServers()
            case .plugins where model.plugins.isEmpty: await model.loadPlugins()
            default: break
            }
        }
    }

    private func presented<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    @ViewBuilder private func problem(_ text: String?) -> some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(chrome.caption)
                .foregroundStyle(theme[.errorTint])
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(chrome.caption).foregroundStyle(theme[.textSecondary])
    }

    private func heading(_ harness: HarnessKind, note: String?, isLoading: Bool) -> some View {
        HStack(spacing: 8) {
            Text(harness.displayName)
                .font(chrome.settingsHeading)
                .foregroundStyle(theme[.textPrimary])
                .accessibilityAddTraits(.isHeader)
            if let note { self.note(note) }
            if isLoading {
                ProgressView().controlSize(.small).accessibilityLabel("Loading")
            }
        }
    }

    // MARK: - Servers

    @ViewBuilder private func servers(_ model: ConnectionsModel) -> some View {
        SettingRow(.mcpServers, "Read and changed through each CLI. Parabolic keeps no copy.") { _ in
            HStack {
                Button("Refresh") {
                    signingIn = false
                    Task { await model.loadServers() }
                }
                Button("Add Server…") { sheet = ServerSheetRequest() }
            }
        }
        problem(model.problem)
        if signingIn { note("Finish signing in in your browser, then choose Refresh.") }
        ForEach(model.harnesses, id: \.self) { harness in
            let listing = model.servers[harness] ?? .init()
            VStack(alignment: .leading, spacing: 4) {
                heading(harness, note: model.serverNote(harness), isLoading: listing.isLoading || model.busy.contains(harness))
                problem(listing.problem)
                if listing.hasLoaded, listing.items.isEmpty, listing.problem == nil { note("No servers.") }
                ForEach(listing.items) { server in
                    serverRow(server, model)
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                }
            }
        }
    }

    private func serverRow(_ server: Connection, _ model: ConnectionsModel) -> some View {
        let isOpen = open == server.id
        let isBusy = model.busy.contains(server.harness)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    open = isOpen ? nil : server.id
                    if !isOpen { Task { await model.loadSecretNames(server) } }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .foregroundStyle(theme[.textTertiary])
                            .frame(width: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).font(chrome.name).foregroundStyle(theme[.textPrimary])
                            note(server.scope.label)
                        }
                        Spacer(minLength: 8)
                        Label {
                            Text(server.status.label).foregroundStyle(theme[.textSecondary])
                        } icon: {
                            Image(systemName: server.status.symbol).foregroundStyle(theme[server.status.tint])
                        }
                        .font(chrome.status)
                        .lineLimit(1)
                    }
                    .padding(.vertical, 6)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityLabel("\(server.name), \(server.scope.label), \(server.status.label)")
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                let toggle = Toggle("\(server.name) on", isOn: Binding(get: { server.isOn == true },
                                                                       set: { on in Task { await model.setEnabled(on, for: server) } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(isBusy || !server.actions.contains(.toggle))
                // Hidden keeps its space, so the statuses stay in one column.
                if server.isOn == nil { toggle.hidden() } else { toggle }
            }
            if isOpen { details(server, model, isBusy: isBusy).padding(.leading, 20).padding(.bottom, 8) }
        }
    }

    @ViewBuilder private func details(_ server: Connection, _ model: ConnectionsModel, isBusy: Bool) -> some View {
        let names = model.secretNames[server.id] ?? server.secretNames
        VStack(alignment: .leading, spacing: 6) {
            switch server.transport {
            case .stdio(let command): field("Command", command)
            case .http(let url): field("Address", url.absoluteString)
            case .other(let raw): field("Transport", raw)
            }
            if let arguments = server.argumentsNote { note(arguments) }
            ForEach(names, id: \.self) { field($0, "••••••") }
            if let tools = server.tools {
                field("Tools (\(tools.count))", tools.isEmpty ? "None" : tools.joined(separator: ", "))
            } else {
                field("Tools", "Not reported")
            }
            if case .failed(let error) = server.status { field("Error", error ?? "No details reported") }
            if let url = server.managementURL {
                note("This server comes from your claude.ai account and can't be changed here.")
                Link("Manage on claude.ai", destination: url).font(chrome.status)
            } else if server.scope == .builtIn {
                note("Parabolic's own server, which agents use to reach each other. It can't be changed.")
            } else if server.actions.isEmpty {
                note("This server can't be changed here.")
            }
            HStack {
                if server.actions.contains(.signIn) {
                    Button("Sign In") {
                        Task {
                            guard let url = await model.signIn(server) else { return }
                            signingIn = true
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if server.actions.contains(.reconnect) {
                    Button("Reconnect") { Task { await model.reconnect(server) } }
                }
                if server.actions.contains(.remove) {
                    if !names.isEmpty {
                        Button("Replace…") {
                            sheet = ServerSheetRequest(form: ServerForm(replacing: server, secretNames: names), replacing: server)
                        }
                    }
                    Button("Remove", role: .destructive) { removing = server }
                }
            }
            .disabled(isBusy)
        }
    }

    private func field(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            note(name)
            Text(value)
                .font(chrome.status)
                .foregroundStyle(theme[.textPrimary])
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Plugins

    @ViewBuilder private func plugins(_ model: ConnectionsModel) -> some View {
        SettingRow(.plugins, "Search to find plugins to install from the marketplaces each CLI knows.") { _ in
            Button("Refresh") { Task { await model.loadPlugins() } }
        }
        TextField("Search plugins", text: $query)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Search plugins")
        problem(model.problem)
        ForEach(model.harnesses, id: \.self) { harness in
            let listing = model.plugins[harness] ?? .init()
            let shown = model.shownPlugins(harness, matching: query)
            VStack(alignment: .leading, spacing: 4) {
                heading(harness, note: model.pluginNote(harness), isLoading: listing.isLoading || model.busy.contains(harness))
                problem(listing.problem)
                if listing.hasLoaded, shown.installed.isEmpty, shown.available.isEmpty, listing.problem == nil {
                    note(query.isEmpty ? "No plugins installed." : "No plugins match.")
                }
                ForEach(shown.installed + shown.available) { plugin in
                    pluginRow(plugin, model)
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                }
                if shown.more > 0 { note("\(shown.more) more. Keep typing to narrow them down.") }
            }
        }
    }

    private func pluginRow(_ plugin: ConnectionPlugin, _ model: ConnectionsModel) -> some View {
        let isBusy = model.busy.contains(plugin.harness)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name).font(chrome.name).foregroundStyle(theme[.textPrimary])
                note([plugin.version, plugin.marketplace, plugin.installed ? plugin.scope.label : nil]
                    .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if plugin.canManage {
                Button("Uninstall") { uninstalling = plugin }
                    .accessibilityLabel("Uninstall \(plugin.name)")
                Toggle("\(plugin.name) on", isOn: Binding(get: { plugin.enabled },
                                                          set: { on in Task { await model.setEnabled(on, for: plugin) } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            } else if plugin.canInstall {
                Button("Install…") {
                    Task { installing = PluginInstall(plugin: plugin, contents: await model.contents(of: plugin)) }
                }
                .accessibilityLabel("Install \(plugin.name)")
            } else {
                note(plugin.installed ? "Can't be changed here" : "Not available")
            }
        }
        .disabled(isBusy)
        .padding(.vertical, 6)
    }
}

/// Names the source and what the plugin brings before anything is installed. A command the
/// marketplace wants run is shown next, and needs its own confirmation.
private struct InstallSheet: View {
    let model: ConnectionsModel
    @State var install: PluginInstall
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        let plugin = install.plugin
        VStack(alignment: .leading, spacing: 12) {
            Text("Install \(plugin.name) for \(plugin.harness.displayName)?")
                .font(chrome.settingsHeading)
                .accessibilityAddTraits(.isHeader)
            Text("Installing a plugin runs someone else's code.")
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    line("Marketplace", plugin.marketplace)
                    if let source = plugin.source { line("Source", source) }
                    if let contents = install.contents {
                        list("Commands and skills", contents.commands)
                        list("Agents", contents.agents)
                        list("Hooks", contents.hooks)
                        list("Servers", contents.servers)
                    } else if model.problem == nil {
                        Text("\(plugin.harness.displayName) doesn't say what a plugin contains before it's installed.")
                    }
                    if let command = install.command {
                        Text("The marketplace runs this command to install it:")
                        Text(command.command).font(.system(size: chrome.captionSize, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .frame(maxHeight: 220)
            if let problem = model.problem {
                Text(problem).font(chrome.caption).foregroundStyle(theme[.errorTint])
            }
            HStack {
                if model.busy.contains(plugin.harness) { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(install.command == nil ? "Install" : "Run Command and Install") {
                    Task {
                        if let command = await model.install(plugin, accepting: install.command?.sha256) {
                            install.command = command
                        } else if model.problem == nil {
                            dismiss()
                        } else {
                            // The problem takes the question's place. Install asks again from the start.
                            install.command = nil
                        }
                    }
                }
                .disabled(model.busy.contains(plugin.harness))
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func line(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(chrome.caption).foregroundStyle(theme[.textSecondary])
            Text(value)
        }
    }

    @ViewBuilder private func list(_ name: String, _ values: [String]) -> some View {
        if !values.isEmpty { line(name, values.joined(separator: ", ")) }
    }
}

private struct ServerSheet: View {
    let model: ConnectionsModel
    private let replacing: Connection?
    @State private var form: ServerForm
    @State private var isConfirming = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    init(model: ConnectionsModel, request: ServerSheetRequest) {
        self.model = model
        replacing = request.replacing
        _form = State(initialValue: request.form)
    }

    private var isBusy: Bool { !model.busy.isDisjoint(with: form.harnesses) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if let replacing {
                    Section {
                        caption("\(replacing.name) is removed and added again, so enter everything in full. The old values can't be read back.")
                        switch replacing.transport {
                        case .stdio(let command): caption("It now runs \(command).")
                        case .http(let url): caption("It now points to \(url.absoluteString).")
                        case .other: EmptyView()
                        }
                    }
                } else {
                    Section("Add to") {
                        ForEach(model.harnesses, id: \.self) { harness in
                            Toggle(harness.displayName, isOn: Binding(
                                get: { form.harnesses.contains(harness) },
                                set: { if $0 { form.harnesses.insert(harness) } else { form.harnesses.remove(harness) } }))
                        }
                    }
                }
                Section {
                    TextField("Name", text: $form.name).disabled(replacing != nil)
                    Picker("Type", selection: $form.kind) {
                        ForEach(ServerForm.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if form.kind == .command {
                        TextField("Command", text: $form.commandLine, prompt: Text("npx -y some-server"))
                        caption("Put secrets under Environment, not in the command.")
                    } else {
                        TextField("Address", text: $form.address, prompt: Text("https://example.com/mcp"))
                    }
                    if replacing == nil {
                        let scopes = model.scopes(for: form.harnesses)
                        Picker("Scope", selection: $form.scope) {
                            ForEach(scopes, id: \.self) { Text($0.label).tag($0) }
                        }
                        ForEach(model.scopeNotes(for: form), id: \.self) { caption($0) }
                    }
                }
                Section(form.secretsTitle) {
                    ForEach($form.secrets) { $secret in
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 4) {
                                caption(form.secretNameTitle).accessibilityHidden(true)
                                TextField(form.secretNameTitle, text: $secret.name).labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                caption("Value").accessibilityHidden(true)
                                SecureField("Value", text: $secret.value)
                                    .labelsHidden()
                                    .accessibilityLabel("Value of \(secret.name)")
                            }
                            Button { form.secrets.removeAll { $0.id == secret.id } } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(secret.name)")
                        }
                    }
                    Button("Add Value") { form.secrets.append(.init()) }
                }
            }
            .formStyle(.grouped)
            if let problem = model.problem {
                Text(problem)
                    .font(chrome.caption)
                    .foregroundStyle(theme[.errorTint])
                    .padding(.horizontal, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(replacing == nil ? "Add" : "Replace") {
                    // A command runs on this Mac, so it's shown in full first.
                    if form.kind == .command { isConfirming = true } else { submit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!form.isComplete || isBusy)
            }
            .padding(20)
        }
        .frame(width: 480, height: 520)
        .onAppear {
            model.problem = nil
            // The picker's selection has to be one of its rows.
            if replacing == nil, let first = model.scopes(for: form.harnesses).first { form.scope = first }
        }
        .onChange(of: form.harnesses) {
            let scopes = model.scopes(for: form.harnesses)
            if let first = scopes.first, !scopes.contains(form.scope) { form.scope = first }
        }
        .confirmationDialog("Run this command as an MCP server?", isPresented: $isConfirming) {
            Button(replacing == nil ? "Add Server" : "Replace Server") { submit() }
        } message: {
            Text("\(form.harnesses.map(\.displayName).sorted().joined(separator: " and ")) will run someone else's code for \(form.name):\n\n\(form.commandLine)")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(chrome.caption).foregroundStyle(theme[.textSecondary])
    }

    private func submit() {
        Task {
            let added = await model.add(form, replacing: replacing)
            form.harnesses.subtract(added)
            if model.problem == nil { dismiss() }
        }
    }
}
