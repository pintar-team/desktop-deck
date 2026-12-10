import CoreGraphics
import Foundation

/// Immutable slice crossing from the decoder thread to the UI. The decoder
/// retains its framebuffer and the UI owns a separate, reusable BGRA image.
public struct PixelPatch {
    public let width: Int, height: Int
    public let rect: CGRect
    private let bytes: Data
    public var full: Bool { bytes.count == width * height * 4 }

    public init(source: UnsafeRawPointer, width: Int, height: Int, damage: CGRect) {
        self.width = width
        self.height = height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let clipped = bounds.intersection(damage.integral)
        let region = clipped.isEmpty || clipped.width * clipped.height >= bounds.width * bounds.height * 0.75
            ? bounds : clipped
        rect = region
        let stride = width * 4, rowBytes = Int(region.width) * 4
        let start = source.advanced(by: Int(region.minY) * stride + Int(region.minX) * 4)
        if rowBytes == stride {
            bytes = Data(bytes: start, count: rowBytes * Int(region.height))
        } else {
            var data = Data(count: rowBytes * Int(region.height))
            data.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                for row in 0..<Int(region.height) {
                    memcpy(out.baseAddress! + row * rowBytes, start + row * stride, rowBytes)
                }
            }
            bytes = data
        }
    }

    public func apply(to pixels: inout Data) {
        if full { pixels = bytes; return }
        precondition(pixels.count == width * height * 4)
        let stride = width * 4, rowBytes = Int(rect.width) * 4
        pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            let start = out.baseAddress! + Int(rect.minY) * stride + Int(rect.minX) * 4
            bytes.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for row in 0..<Int(rect.height) {
                    memcpy(start + row * stride, source.baseAddress! + row * rowBytes, rowBytes)
                }
            }
        }
    }
}
