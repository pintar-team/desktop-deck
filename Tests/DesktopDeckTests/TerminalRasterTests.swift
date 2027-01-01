import AppKit
import SwiftTerm
import XCTest
@testable import DesktopDeck

final class TerminalRasterTests: XCTestCase, TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) { XCTFail("Preview generated input") }

    private func render(_ text: String) throws -> CGImage {
        let term = Terminal(delegate: self, options: TerminalOptions(cols: 8, rows: 4, ansi256PaletteStrategy: .xterm))
        term.feed(text: text)
        let before = term.contentSnapshot(region: .viewport)
        let image = try XCTUnwrap(TerminalRaster(before).draw(PreviewGeometry(width: 64, height: 64, detailed: false)))
        XCTAssertEqual(term.contentSnapshot(region: .viewport), before)
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 64)
        return image
    }

    private func rgb(_ image: CGImage, _ x: Int, _ y: Int) throws -> Int {
        let bytes = try XCTUnwrap(image.dataProvider?.data)
        let rgb = bytes as Data
        let start = y * image.bytesPerRow + x * 4
        guard x >= 0, y >= 0, x < image.width, y < image.height else { XCTFail("Outside bitmap"); return 0 }
        return (0...2).reduce(0) { ($0 << 8) | Int(rgb[start + $1]) }
    }

    func testBackgroundsInverseAndWideColumns() throws {
        let image = try render("界\u{1b}[48;2;12;34;56m \u{1b}[0;38;5;196;7m \u{1b}[0m\r\n\u{1b}[48;5;46m   ")
        XCTAssertEqual(try rgb(image, 20, 7), 0x0c2238)
        XCTAssertEqual(try rgb(image, 28, 7), 0xff0000)
        XCTAssertEqual(try rgb(image, 20, 23), 0x00ff00)
    }

    func testVisibleTextRetainsColorAndConcealedTextStaysHidden() throws {
        let image = try render("\u{1b}[38;2;0;255;0;1mЖ\r\n\u{1b}[8mSECRET")
        var green = 0
        for y in 0..<16 {
            for x in 0..<8 { green = max(green, try rgb(image, x, y) & 0x00ff00) }
            for x in 0..<48 { XCTAssertEqual(try rgb(image, x, y + 16), 0) }
        }
        XCTAssertGreaterThan(green, 0x008000)
    }

    func testPreviewResolutionIsBoundedAndFitsTheWholeViewport() throws {
        let term = Terminal(delegate: self, options: TerminalOptions(cols: 200, rows: 50))
        term.feed(text: "\u{1b}[50;200H\u{1b}[48;2;255;0;0m ")
        let renderer = TerminalRaster(term.contentSnapshot(region: .viewport))
        let strip = try XCTUnwrap(renderer.draw(.init(width: 320, height: 165, detailed: false)))
        XCTAssertEqual(strip.width, 320)
        XCTAssertEqual(strip.height, 160)
        let large = try XCTUnwrap(renderer.draw(.init(width: 8000, height: 5000, detailed: true)))
        XCTAssertEqual(large.width, 1920)
        XCTAssertEqual(large.height, 960)
        XCTAssertEqual(try rgb(large, 1915, 950), 0xff0000)
    }

    func testReusedRowsMatchFullRedrawAfterEraseAndPaletteChange() throws {
        let term = Terminal(delegate: self, options: TerminalOptions(cols: 91, rows: 27))
        let geometry = PreviewGeometry(width: 350, height: 245, detailed: false)
        term.feed(text: (1...27).map { "\u{1b}[\($0);1H\u{1b}[41;97m Line \($0) ┃ \u{1b}[0m" }.joined())
        let initial = TerminalRaster(term.contentSnapshot(region: .viewport))
        let image = try XCTUnwrap(initial.draw(geometry))
        let cache = try XCTUnwrap(initial.cache)
        XCTAssertTrue(TerminalRaster(term.contentSnapshot(region: .viewport)).draw(geometry, reusing: cache) === image)
        for change in ["\u{1b}[10;1H\u{1b}[2K", "\u{1b}[11;1H\u{1b}[7mЖ🚀\u{1b}[0m",
                       "\u{1b}]4;1;#0066ff\u{7}", "\u{1b}[2J"] {
            term.feed(text: change)
            let current = term.contentSnapshot(region: .viewport)
            let expected = try XCTUnwrap(TerminalRaster(current).draw(geometry))
            let updated = try XCTUnwrap(TerminalRaster(current).draw(geometry, reusing: cache))
            let a = try XCTUnwrap(expected.dataProvider?.data) as Data
            let b = try XCTUnwrap(updated.dataProvider?.data) as Data
            XCTAssertEqual(a, b, change.debugDescription)
        }
    }
}
