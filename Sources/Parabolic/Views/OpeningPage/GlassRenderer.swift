import Metal
import ParabolicKit
import simd

/// Matches GlassUniforms in Glass.metal. Lengths on the page are in pixels.
struct GlassUniforms {
    var size = SIMD2<Float>(), focus = SIMD2<Float>()
    var ball = SIMD2<Float>(), stretch = SIMD2<Float>()
    var jitter = SIMD2<Float>()
    var arms = SIMD2(GlassBowl.arms.lowerBound, GlassBowl.arms.upperBound)
    /// Pixels in one focal length.
    var scale: Float = 1
    var light: Float = 0, ballOpacity: Float = 1
    var isDark: UInt32 = 1
}

/// Matches GlassFrame in Glass.metal.
struct GlassFrame {
    let toObject: simd_float3x3, toWorld: simd_float3x3, turn: simd_float3x3
    let wall: SIMD3<Float>

    init(lean: SIMD2<Float>, tint: GlassTint) {
        func rotation(_ angle: Float, _ axis: SIMD3<Float>) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: angle, axis: axis)) }
        toWorld = rotation(lean.x - 0.55, [0, 1, 0]) * rotation(lean.y + 0.20, [1, 0, 0]) * rotation(-0.18, [0, 0, 1])
        toObject = toWorld.transpose
        turn = tint.turn
        wall = tint.wall
    }

    /// Down the screen, in the parabola's plane.
    var down: SIMD2<Float> {
        let down = toObject * SIMD3<Float>(0, -1, 0)
        return simd_normalize(SIMD2(down.x, down.y))
    }
}

/// Matches CodeUniforms in Glass.metal.
private struct CodeUniforms {
    var cell: SIMD2<Float>, grid: SIMD2<Float>
    var entrance: Float
}

/// What every page's glass is drawn with, made once.
private struct GlassPipelines {
    let device: any MTLDevice, queue: any MTLCommandQueue
    let trace, resolve, shadow, photon, fade, pick, print: any MTLRenderPipelineState

    /// nil on a Mac without Metal, where the page goes without its glass.
    static let shared = GlassPipelines()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat,
                      blend: (source: MTLBlendFactor, destination: MTLBlendFactor)? = nil) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            if let blend {
                color.isBlendingEnabled = true
                (color.sourceRGBBlendFactor, color.destinationRGBBlendFactor) = blend
                (color.sourceAlphaBlendFactor, color.destinationAlphaBlendFactor) = blend
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        do {
            trace = try pipeline("glassFull", "glassTrace", .rgba16Float, blend: (.blendAlpha, .oneMinusBlendAlpha))
            resolve = try pipeline("glassFull", "glassResolve", GlassRenderer.format)
            shadow = try pipeline("glassFull", "glassShadow", .r16Float)
            photon = try pipeline("glassPhoton", "glassPhotonFrag", .rgba16Float, blend: (.one, .one))
            fade = try pipeline("glassFull", "glassFade", .rgba16Float, blend: (.zero, .blendAlpha))
            pick = try pipeline("glassFull", "glassPick", .rgba16Float)
            print = try pipeline("glassFull", "glassPrint", GlassRenderer.format)
        } catch {
            NSLog("Parabolic: the opening page has no glass, because its shaders didn't load: %@", String(describing: error))
            return nil
        }
        self.device = device
        self.queue = queue
    }

    func texture(_ format: MTLPixelFormat, width: Int, height: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }
}

/// Draws the glass a sample at a time: the first is a whole picture, and later ones refine it while nothing moves.
final class GlassRenderer {
    static let format = MTLPixelFormat.bgr10a2Unorm
    /// Samples after which another can't be seen.
    static let samples = 32
    private static let causticSide = 768

    /// Draws the scene in ASCII, with characters this many pixels wide, rained in as far as `entrance`, 0...1.
    struct Code {
        let letterWidth: Int
        let entrance: Float
    }

    private let pipelines: GlassPipelines
    private let caustic: any MTLTexture, shadow: any MTLTexture
    private var gathered: (any MTLTexture)?
    private var sheet: CodeSheet?
    /// Each cell's color and character.
    private var cells: (any MTLTexture)?
    /// The sets of photons the caustic averages, and what they were cast for.
    private var photonSets = 0
    private var nextSet = 0
    private var castFor: (toWorld: simd_float3x3, isDark: UInt32)?

    var device: any MTLDevice { pipelines.device }

    init?() {
        guard let pipelines = GlassPipelines.shared,
              let caustic = pipelines.texture(.rgba16Float, width: Self.causticSide, height: Self.causticSide),
              let shadow = pipelines.texture(.r16Float, width: Self.causticSide, height: Self.causticSide) else { return nil }
        self.pipelines = pipelines
        self.caustic = caustic
        self.shadow = shadow
    }

    /// Encodes one sample into `target`. The caller presents and commits.
    func draw(_ uniforms: GlassUniforms, _ frame: GlassFrame, sample: Int, code: Code?, into target: any MTLTexture) -> (any MTLCommandBuffer)? {
        var uniforms = uniforms, frame = frame
        var traced = (width: target.width, height: target.height)
        var printing: (sheet: CodeSheet, cells: any MTLTexture, uniforms: CodeUniforms)?
        if let code {
            if sheet?.cellWidth != code.letterWidth { sheet = CodeSheet(device: device, cellWidth: code.letterWidth) }
            if let sheet {
                // Rounded up, so the page is covered to its edges.
                let columns = (target.width + sheet.cellWidth - 1) / sheet.cellWidth
                let rows = (target.height + sheet.cellHeight - 1) / sheet.cellHeight
                if cells?.width != columns || cells?.height != rows {
                    cells = pipelines.texture(.rgba16Float, width: columns, height: rows)
                }
                guard let cells else { return nil }
                traced = (columns * CodeSheet.texels.x, rows * CodeSheet.texels.y)
                let shrink = Float(CodeSheet.texels.x) / Float(sheet.cellWidth)
                uniforms.focus *= shrink
                uniforms.scale *= shrink
                printing = (sheet, cells, CodeUniforms(cell: SIMD2(Float(sheet.cellWidth), Float(sheet.cellHeight)),
                                                       grid: SIMD2(Float(columns), Float(rows)), entrance: code.entrance))
            }
        }
        if gathered?.width != traced.width || gathered?.height != traced.height {
            gathered = pipelines.texture(.rgba16Float, width: traced.width, height: traced.height)
        }
        guard let gathered, let buffer = pipelines.queue.makeCommandBuffer() else { return nil }
        uniforms.size = SIMD2(Float(traced.width), Float(traced.height))
        if sample > 0 { uniforms.jitter = SIMD2(Self.halton(sample, 2), Self.halton(sample, 3)) - 0.5 }

        func pass(_ texture: any MTLTexture, _ load: MTLLoadAction, _ body: (any MTLRenderCommandEncoder) -> Void) {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = texture
            descriptor.colorAttachments[0].loadAction = load
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<GlassUniforms>.stride, index: 0)
            encoder.setVertexBytes(&frame, length: MemoryLayout<GlassFrame>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlassUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<GlassFrame>.stride, index: 1)
            body(encoder)
            encoder.endEncoding()
        }

        if sample == 0 {
            pass(shadow, .dontCare) { encoder in
                var side = Float(Self.causticSide)
                encoder.setFragmentBytes(&side, length: MemoryLayout<Float>.stride, index: 2)
                Self.fill(encoder, with: pipelines.shadow)
            }
        }
        castPhotons(uniforms, frame, pass: pass)
        pass(gathered, sample == 0 ? .dontCare : .load) { encoder in
            encoder.setBlendColor(red: 0, green: 0, blue: 0, alpha: 1 / Float(sample + 1))
            encoder.setFragmentTexture(caustic, index: 0)
            encoder.setFragmentTexture(shadow, index: 1)
            Self.fill(encoder, with: pipelines.trace)
        }
        if var printing {
            let length = MemoryLayout<CodeUniforms>.stride
            pass(printing.cells, .dontCare) { encoder in
                encoder.setFragmentBytes(&printing.uniforms, length: length, index: 2)
                encoder.setFragmentBuffer(printing.sheet.shapes, offset: 0, index: 3)
                encoder.setFragmentTexture(gathered, index: 0)
                Self.fill(encoder, with: pipelines.pick)
            }
            pass(target, .dontCare) { encoder in
                encoder.setFragmentBytes(&printing.uniforms, length: length, index: 2)
                encoder.setFragmentTexture(printing.cells, index: 0)
                encoder.setFragmentTexture(printing.sheet.atlas, index: 1)
                Self.fill(encoder, with: pipelines.print)
            }
        } else {
            pass(target, .dontCare) { encoder in
                encoder.setFragmentTexture(gathered, index: 0)
                Self.fill(encoder, with: pipelines.resolve)
            }
        }
        return buffer
    }

    /// The light the glass gathers on the wall, as a running average of photon sets that land between each
    /// other. Moving glass keeps the average short, so the light follows it; still glass lets it settle.
    private func castPhotons(_ uniforms: GlassUniforms, _ frame: GlassFrame,
                             pass: (any MTLTexture, MTLLoadAction, (any MTLRenderCommandEncoder) -> Void) -> Void) {
        if castFor?.isDark != uniforms.isDark {
            photonSets = 0
        } else if castFor?.toWorld != frame.toWorld {
            photonSets = min(photonSets, 5)
        }
        castFor = (frame.toWorld, uniforms.isDark)
        let side = 420, reach: Float = 5, dot: Float = 9
        var texels = Float(Self.causticSide)
        // Each photon's share of the light, spread over the dot it draws.
        let share = pow(2 * reach / Float(side), 2) / (pow(2 * 5.2 / texels, 2) * .pi * dot * dot / 12)
        for _ in 0..<(photonSets == 0 ? 6 : photonSets < 64 ? 1 : 0) {
            let weight = 1 / Float(photonSets + 1)
            var grid = SIMD4(Float(side), reach, dot, Float(nextSet))
            var gain = share * weight
            pass(caustic, photonSets == 0 ? .clear : .load) { encoder in
                encoder.setBlendColor(red: 0, green: 0, blue: 0, alpha: 1 - weight)
                Self.fill(encoder, with: pipelines.fade)
                encoder.setRenderPipelineState(pipelines.photon)
                encoder.setVertexBytes(&texels, length: MemoryLayout<Float>.stride, index: 2)
                encoder.setVertexBytes(&grid, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                encoder.setFragmentBytes(&gain, length: MemoryLayout<Float>.stride, index: 0)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: side * side)
            }
            photonSets += 1
            // Always the next in the sequence, or the sets wouldn't land between each other.
            nextSet = (nextSet + 1) % 1024
        }
    }

    private static func fill(_ encoder: any MTLRenderCommandEncoder, with pipeline: any MTLRenderPipelineState) {
        encoder.setRenderPipelineState(pipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// Evenly scattered points, for smoothing edges.
    private static func halton(_ index: Int, _ base: Int) -> Float {
        var fraction: Float = 1, result: Float = 0, index = index
        while index > 0 {
            fraction /= Float(base)
            result += fraction * Float(index % base)
            index /= base
        }
        return result
    }
}
