import SwiftUI
import ParabolicKit

/// What the tree says while there is none, under a sketch of the smallest that branches.
struct AgentTreeEmpty: View {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 20) {
            sketch
            VStack(spacing: 6) {
                Text("No agents are working together")
                    .font(chrome.resultTitle)
                    .foregroundStyle(theme[.textPrimary])
                Text("When an agent starts or messages another agent, or runs a subagent, they appear here with a line between them. Each leaves when it finishes.")
                    .font(chrome.settingTitle)
                    .foregroundStyle(theme[.textSecondary])
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 360)
        }
        .padding(24)
    }

    private var sketch: some View {
        let root = CGPoint(x: 14, y: 36), ends = [CGPoint(x: 126, y: 14), CGPoint(x: 126, y: 58)]
        return ZStack(alignment: .topLeading) {
            ForEach(ends, id: \.y) { end in
                AgentTreeLine(from: root, to: end, fromRadius: 14, toRadius: 11).stroke(lineWidth: 1.5).modifier(AgentTreeLineColor())
            }
            Circle().strokeBorder(theme[.textTertiary], lineWidth: 1.5).frame(width: 24, height: 24).position(root)
            ForEach(ends, id: \.y) { end in
                Circle().strokeBorder(theme[.textTertiary], lineWidth: 1.5).frame(width: 18, height: 18).position(end)
            }
        }
        .frame(width: 140, height: 72)
        .accessibilityHidden(true)
    }
}
