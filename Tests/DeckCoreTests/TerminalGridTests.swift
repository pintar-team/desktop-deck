import XCTest
import DeckCore

final class TerminalGridTests: XCTestCase {
    func testAutoAndFitAllAtWindowExtremes() {
        for count in [1, 2, 6, 12, 32, 150] {
            for (width, height) in [(550.0, 360.0), (1440, 900), (3840, 1080)] {
                let fit = TerminalGridLayout(count: count, width: width, height: height, preference: -1)
                let rows = (count + fit.columns - 1) / fit.columns
                XCTAssertEqual(fit.height * Double(rows), height, accuracy: 0.001)
                let auto = TerminalGridLayout(count: count, width: width, height: height)
                XCTAssertGreaterThanOrEqual(width / Double(auto.columns), 252)
                XCTAssertGreaterThan(auto.height, 140)
            }
        }
    }

    func testContinuousColumnsAndEmptyConnection() {
        let grid = TerminalGridLayout(count: 40, width: 1200, height: 720, preference: 4)
        XCTAssertEqual(grid.columns, 4)
        XCTAssertGreaterThan(grid.height * 10, 720)
        let empty = TerminalGridLayout(count: 1, width: 800, height: 530, preference: 5)
        XCTAssertEqual(empty.columns, 1)
        XCTAssertEqual(empty.height, 530)
    }
}
