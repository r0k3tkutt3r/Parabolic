import SwiftUI
import ParabolicKit

extension EnvironmentValues {
    @Entry var pausesActivityOrbs = false
}

struct ComposerActivityBand: View {
    let activity: ComposerActivity
    let shape: RoundedRectangle
    @State private var sweep = 0
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            if activity.showsBand {
                ZStack(alignment: .top) {
                    stripe(opacity: 0.48, falloff: 0.10)
                        .padding(.horizontal, 12)
                    stripe(opacity: 0.8, falloff: 0.10)
                        .frame(width: width * 0.62)
                        .keyframeAnimator(initialValue: 1.0, trigger: sweep) { stripe, position in
                            stripe.offset(x: width * position)
                        } keyframes: { _ in
                            MoveKeyframe(-1.0)
                            LinearKeyframe(1.0, duration: 5)
                        }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: activity) { previous, current in
            if current.startsSweep(after: previous) { sweep += 1 }
        }
    }

    private func stripe(opacity: Double, falloff: Double) -> some View {
        let gradient = LinearGradient(
            stops: [.init(color: .clear, location: 0),
                    .init(color: theme[.accent], location: 0.32),
                    .init(color: theme[.statusWorking], location: 0.68),
                    .init(color: .clear, location: 1)],
            startPoint: .leading, endPoint: .trailing
        )
        return gradient
            .frame(height: 20)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    Rectangle().opacity(opacity).frame(height: 2)
                    LinearGradient(colors: [.black.opacity(falloff), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                }
            }
    }
}
