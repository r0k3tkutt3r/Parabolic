import AppKit
import Metal

/// What printing the page's art in ASCII needs, at one character width in pixels.
struct CodeSheet {
    /// Printable ASCII, from the space up.
    private static let characters = 95
    /// The grid a character's shape is told apart on, and the one the scene is traced into under each.
    static let texels = (x: 4, y: 8)

    let cellWidth: Int
    var cellHeight: Int { cellWidth * 2 }
    /// Every character side by side in one row.
    let atlas: any MTLTexture
    /// Each character's coverage on the `texels` grid, blurred, with the densest at 1.
    let shapes: any MTLBuffer

    init?(device: any MTLDevice, cellWidth: Int) {
        self.cellWidth = cellWidth
        let height = cellWidth * 2, rowWidth = Self.characters * cellWidth
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(cellWidth) / 0.602 * 0.98, weight: .semibold)
        var bytes = [UInt8](repeating: 0, count: rowWidth * height)
        let drawn = bytes.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: rowWidth, height: height, bitsPerComponent: 8, bytesPerRow: rowWidth,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            for index in 0..<Self.characters {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(UnicodeScalar(UInt8(32 + index))),
                                                                               attributes: [.font: font, .foregroundColor: NSColor.white]))
                context.saveGState()
                context.clip(to: CGRect(x: index * cellWidth, y: 0, width: cellWidth, height: height))
                context.textPosition = CGPoint(x: CGFloat(index * cellWidth), y: (CGFloat(height) - font.ascender - font.descender) / 2)
                CTLineDraw(line, context)
                context.restoreGState()
            }
            return true
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: rowWidth, height: height, mipmapped: false)
        guard drawn, let atlas = device.makeTexture(descriptor: descriptor) else { return nil }
        atlas.replace(region: MTLRegionMake2D(0, 0, rowWidth, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: rowWidth)

        let across = Self.texels.x, down = Self.texels.y, sigma = Float(cellWidth) * 0.17
        var shapes = [Float](repeating: 0, count: Self.characters * across * down)
        for index in 0..<Self.characters {
            for y in 0..<down {
                for x in 0..<across {
                    let centerX = (Float(x) + 0.5) / Float(across) * Float(cellWidth), centerY = (Float(y) + 0.5) / Float(down) * Float(height)
                    var sum: Float = 0, total: Float = 0
                    for row in 0..<height {
                        for column in 0..<cellWidth {
                            let dx = Float(column) + 0.5 - centerX, dy = Float(row) + 0.5 - centerY
                            let weight = exp(-(dx * dx + dy * dy) / (2 * sigma * sigma))
                            sum += weight * Float(bytes[row * rowWidth + index * cellWidth + column]) / 255
                            total += weight
                        }
                    }
                    shapes[(index * down + y) * across + x] = sum / total
                }
            }
        }
        // Not the very densest, or a few heavy characters would leave the rest faint.
        let peak = shapes.sorted()[Int(Double(shapes.count) * 0.985)]
        shapes = shapes.map { min($0 / peak, 1) }
        guard let buffer = device.makeBuffer(bytes: shapes, length: shapes.count * MemoryLayout<Float>.stride) else { return nil }
        self.atlas = atlas
        self.shapes = buffer
    }
}
