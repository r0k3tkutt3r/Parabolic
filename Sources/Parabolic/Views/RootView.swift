import SwiftUI
import ParabolicKit

struct RootView: View {
    var body: some View {
        NavigationSplitView {
            List {
                Text("Workspaces").foregroundStyle(.secondary)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            ContentUnavailableView("No agent selected", systemImage: "sparkles")
        }
        .frame(minWidth: 800, minHeight: 500)
    }
}
