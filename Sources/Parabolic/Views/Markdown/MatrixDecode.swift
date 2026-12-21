import SwiftUI

extension EnvironmentValues {
    @Entry var matrixDecodesText = false
}

struct MatrixDecode: ViewModifier {
    let source: () -> String
    @Environment(\.matrixDecodesText) private var isEnabled
    @Environment(\.theme) private var theme
    @State private var frame = 0
    @State private var revealFrames: [Int: Int] = [:]

    func body(content: Content) -> some View {
        if isEnabled {
            let text = source()
            content
                .textRenderer(MatrixGlyphs(frame: frame, revealFrames: revealFrames, color: theme[.accent]))
                .onAppear { scrambleChanges(in: text, from: "") }
                .onChange(of: text) { previous, text in scrambleChanges(in: text, from: previous) }
                .task(id: !revealFrames.isEmpty) {
                    while !revealFrames.isEmpty {
                        do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                        frame += 1
                        revealFrames = revealFrames.filter { $0.value > frame }
                    }
                }
                .onDisappear { revealFrames.removeAll() }
        } else {
            content
        }
    }

    private func scrambleChanges(in text: String, from previous: String) {
        let sharedLength = zip(previous.utf16, text.utf16).prefix { $0 == $1 }.count
        revealFrames = revealFrames.filter { $0.key < sharedLength }
        let start = max(sharedLength, text.utf16.count - 48)
        let tail = text.utf16.dropFirst(start)
        let length = tail.count
        for (index, unit) in zip(start..., tail) {
            guard unit > 32, unit != 127 else { continue }
            revealFrames[index] = frame + 3 + (index - start) * 4 / length
        }
    }
}

private struct MatrixGlyphs: TextRenderer {
    let frame: Int
    let revealFrames: [Int: Int]
    let color: Color
    private static let glyphs = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let runs = layout.joined()
        guard !revealFrames.isEmpty, let origin = runs.lazy.compactMap({ $0.characterIndices.min() }).min() else {
            for line in layout { context.draw(line) }
            return
        }

        for run in runs {
            if run.characterIndices.contains(where: { revealFrames[origin.distance(to: $0)] != nil }) {
                for glyph in run { draw(glyph, from: origin, in: context) }
            } else {
                context.draw(run)
            }
        }
    }

    private func draw(_ glyph: Text.Layout.RunSlice, from origin: Text.Layout.CharacterIndex,
                      in context: GraphicsContext) {
        let bounds = glyph.typographicBounds.rect
        guard bounds.width > 0,
              let index = glyph.characterIndices.first.map({ origin.distance(to: $0) }),
              revealFrames[index] != nil else {
            context.draw(glyph)
            return
        }
        let symbol = Self.glyphs[(index * 13 + frame * 17) % Self.glyphs.count]
        let size = min(bounds.height * 0.72, bounds.width * 1.55)
        let replacement = Text(String(symbol))
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(color)
        context.draw(replacement, at: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}
