import MetalKit

/// One upload per sequence, shared by the large view and its filmstrip tile.
/// Ping-pong textures need both the current and previous dirty region.
@MainActor final class FrameTextures {
    private(set) var current: MTLTexture?
    private(set) var previous: MTLTexture?
    private var sequence = -1
    private var priorDamage = CGRect.null

    func discard() {
        current = nil; previous = nil; sequence = -1
    }

    func upload(_ frame: Frame, device: MTLDevice, blend: Bool) {
        guard sequence != frame.sequence else { return }
        let bounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let consecutive = frame.sequence == sequence + 1
        var rect = consecutive ? frame.damage : bounds
        if blend {
            if previous == nil { rect = bounds }
            else { rect = rect.union(priorDamage) }
            swap(&current, &previous)
        } else { previous = nil }
        if current == nil {
            rect = bounds
            current = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: frame.width, height: frame.height, mipmapped: false))
        }
        guard let current else { return }
        let x = Int(rect.minX), y = Int(rect.minY)
        let region = MTLRegionMake2D(x, y, Int(rect.width), Int(rect.height))
        frame.pixels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            current.replace(region: region, mipmapLevel: 0,
                            withBytes: base + 4 * (y * frame.width + x), bytesPerRow: frame.width * 4)
        }
        priorDamage = consecutive ? frame.damage : bounds
        sequence = frame.sequence
    }
}
