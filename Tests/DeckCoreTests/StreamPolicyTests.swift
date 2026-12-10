import CoreGraphics
import XCTest
@testable import DeckCore

final class StreamPolicyTests: XCTestCase {
    private func policy(_ count: Int = 6, grid: Bool = false, window: Bool = true,
                        active: Bool = true, focused: Bool = false, visible: Bool = true) -> StreamPolicy {
        .resolve(windowVisible: window, active: active, focused: focused, previewVisible: visible,
                 overview: grid, count: count)
    }

    func testVisiblePreviewBudgets() {
        XCTAssertEqual(policy().fps, 3)
        XCTAssertEqual(policy(15).fps, 2)
        XCTAssertEqual(policy(7, grid: true).fps, 6)
        XCTAssertEqual(policy(16, grid: true).fps, 3)
        for n in 1...1000 { XCTAssertLessThanOrEqual(policy(n).fps * Double(n), 30.000001) }
        for n in 1...1000 { XCTAssertLessThanOrEqual(policy(n, grid: true).fps * Double(n), 48.000001) }
        XCTAssertEqual(policy(0, focused: true).fps, 30)
        XCTAssertEqual(policy(active: false, focused: true).fps, 8)
        XCTAssertEqual(policy(visible: false).fps, 1)
        XCTAssertEqual(policy(window: false, focused: true).fps, 0.2)
        XCTAssertEqual(StreamPolicy.capture.fps, 30)
    }

    func testQualityIsTemporaryAndDoesNotContaminateAuto() {
        for p in [policy(), policy(grid: true), policy(window: false), policy(visible: false),
                  policy(active: false, focused: true), .capture] {
            for delta in [0.03, 0.5, 1.0, 5.0] {
                XCTAssertEqual(p.adaptedQuality(7, frameInterval: delta), 7)
            }
        }
        let focus = policy(focused: true)
        XCTAssertEqual(focus.adaptedQuality(7, frameInterval: 0.5), 6)
        XCTAssertEqual(focus.adaptedQuality(7, frameInterval: 0.05), 8)
        XCTAssertEqual(focus.encoding(profile: "text", adaptive: 7).quality, -1)
        XCTAssertEqual(policy().encoding(profile: "text", adaptive: 7).quality, 3)
        XCTAssertEqual(policy(grid: true).encoding(profile: "economy", adaptive: 7).quality, 3)
        XCTAssertEqual(StreamPolicy.capture.encoding(profile: "balanced", adaptive: 4).quality, 7)
    }

    func testDirtyPatchPreservesSurroundingPixelsAndOwnsItsBytes() {
        let w = 17, h = 11
        let image = Data((0..<(w*h*4)).map { UInt8(truncatingIfNeeded: $0) })
        for rect in [CGRect(x: 0,y: 0,width: w,height: h), CGRect(x: 2,y: 4,width: 3,height: 5),
                     CGRect(x: 0,y: 7,width: w,height: 3), CGRect(x: 16,y: 10,width: 1,height: 1)] {
            var decoder = image
            let patch = decoder.withUnsafeBytes { PixelPatch(source: $0.baseAddress!,width: w,height: h,damage: rect) }
            decoder.resetBytes(in: 0..<decoder.count)
            var pixels = Data(count: image.count)
            patch.apply(to: &pixels)
            for i in pixels.indices {
                let point = CGPoint(x: (i/4)%w, y: (i/4)/w)
                XCTAssertEqual(pixels[i], rect.contains(point) ? image[i] : 0)
            }
        }
    }
}
