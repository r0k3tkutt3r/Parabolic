import SwiftUI
import AppKit
import ParabolicKit
import simd

/// The opening page's art: a glass parabola with a ball at its focus, lit while a project is chosen.
struct GlassStage: NSViewRepresentable {
    let glass: OpeningLayout.Glass
    let chosen: URL?
    let launcher: GlassLauncher
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.motion) private var motion

    func makeNSView(context: Context) -> GlassStageView { GlassStageView() }

    func updateNSView(_ view: GlassStageView, context: Context) {
        launcher.view = view
        let tint = GlassTint(theme: theme.file, dark: colorScheme == .dark)
        // The characters are drawn as light on dark, so a Matrix file edited to a light surface keeps the glass.
        view.show(GlassStageView.Scene(glass: glass, tint: tint, chosen: chosen, isStill: motion.reduced,
                                       isCode: theme.isMatrix && tint.isDark))
    }
}

/// Sends the ball off as the page goes. A view on its way out gets no more updates, so this asks it directly.
final class GlassLauncher {
    fileprivate weak var view: GlassStageView?
    func launch() { view?.launch() }
}

final class GlassStageView: NSView {
    struct Scene: Equatable {
        let glass: OpeningLayout.Glass
        let tint: GlassTint
        let chosen: URL?
        let isStill: Bool
        let isCode: Bool
    }

    private let renderer = GlassRenderer()
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var scene: Scene?
    private var ball = FocusBall()
    private var stillBall = StillBall(isChosen: false)
    /// How far the glass turns toward the pointer, in radians.
    private var lean = SIMD2<Float>(), leanVelocity = SIMD2<Float>(), leanTarget = SIMD2<Float>()
    /// The next sample to draw; 0 starts the picture over.
    private var sample = 0
    /// How far the code has rained in, 0...1.
    private var entrance: Float = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metal.device = renderer?.device
        metal.pixelFormat = GlassRenderer.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metal.isOpaque = true
        layer = metal
        layerContentsRedrawPolicy = .duringViewResize
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ new: Scene) {
        guard new != scene else { return }
        if new.isStill, scene?.isStill != true { stillBall = StillBall(isChosen: new.chosen != nil) }
        if let old = scene?.chosen, let chosen = new.chosen, old != chosen { ball.nudge() }
        if new.isStill {
            entrance = 1
        } else if new.isCode, scene?.isCode != true {
            entrance = 0
        }
        scene = new
        wake()
    }

    func launch() {
        ball.launch()
        leanVelocity += SIMD2(0.35, 0.9)
        wake()
    }

    private func wake() {
        sample = 0
        guard let link, link.isPaused else { return }
        lastTick = nil
        link.isPaused = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil, renderer != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        metal.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard size.width >= 1, size.height >= 1, size != metal.drawableSize else { return }
        metal.drawableSize = size
        wake()
        // With the resize itself, or the old picture would be stretched for a frame.
        draw(withLayout: true)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard let scene, !scene.isStill, bounds.width > 0, bounds.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        leanTarget = SIMD2(Float((point.x - scene.glass.focus.x) / bounds.width) * 0.26,
                           Float((point.y - scene.glass.focus.y) / bounds.height) * 0.20)
        wake()
    }

    override func mouseExited(with event: NSEvent) {
        leanTarget = .zero
        wake()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let elapsed = Float(min(max(now - (lastTick ?? now - 1 / 60), 0.001), 1 / 30))
        lastTick = now
        let moves = advance(elapsed)
        if moves { sample = 0 }
        draw()
        if !moves, sample >= GlassRenderer.samples { link.isPaused = true }
    }

    /// Moves everything on by `elapsed` seconds. Returns whether anything still moves.
    private func advance(_ elapsed: Float) -> Bool {
        guard let scene else { return false }
        if scene.isStill {
            lean = .zero
            leanTarget = .zero
            leanVelocity = .zero
            return stillBall.step(elapsed, isChosen: scene.chosen != nil)
        }
        let frequency: Float = 8.5
        leanVelocity += ((leanTarget - lean) * frequency * frequency - leanVelocity * 2 * 0.62 * frequency) * elapsed
        lean += leanVelocity * elapsed
        let leans = simd_length(leanTarget - lean) >= 0.0004 || simd_length(leanVelocity) >= 0.002
        if !leans {
            lean = leanTarget
            leanVelocity = .zero
        }
        ball.down = GlassFrame(lean: lean, tint: scene.tint).down
        // Just above the page, over the long arm.
        let top = Float(scene.glass.focus.y / scene.glass.scale) + 1
        ball.entry = -ball.down * top + SIMD2(-ball.down.y, ball.down.x) * 1.5
        let rains = scene.isCode && entrance < 1
        if rains { entrance = min(entrance + elapsed / 1.6, 1) }
        var ballMoves = false
        // In steps short enough for the bowl's curve.
        for _ in 0..<4 where ball.step(elapsed / 4, isChosen: scene.chosen != nil) { ballMoves = true }
        return leans || ballMoves || rains
    }

    private func draw(withLayout: Bool = false) {
        guard let scene, let renderer, metal.drawableSize.width >= 1, scene.glass.scale > 0 else { return }
        metal.presentsWithTransaction = withLayout
        let frame = GlassFrame(lean: lean, tint: scene.tint)
        let pixels = Float(metal.contentsScale)
        var uniforms = GlassUniforms()
        uniforms.focus = SIMD2(Float(scene.glass.focus.x), Float(scene.glass.focus.y)) * pixels
        uniforms.scale = Float(scene.glass.scale) * pixels
        uniforms.isDark = scene.tint.isDark ? 1 : 0
        if scene.isStill {
            uniforms.ball = stillBall.position(down: frame.down)
            uniforms.ballOpacity = stillBall.opacity
            uniforms.light = stillBall.light * stillBall.opacity
        } else {
            uniforms.ball = ball.position
            uniforms.light = ball.light
            uniforms.stretch = ball.velocity * min(0.011, 0.5 / max(simd_length(ball.velocity), 0.1))
        }
        let code = scene.isCode ? GlassRenderer.Code(letterWidth: Int((Float(scene.glass.letterWidth) * pixels).rounded()), entrance: entrance) : nil
        guard let drawable = metal.nextDrawable(),
              let buffer = renderer.draw(uniforms, frame, sample: sample, code: code, into: drawable.texture) else { return }
        if withLayout {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
        sample += 1
    }
}
