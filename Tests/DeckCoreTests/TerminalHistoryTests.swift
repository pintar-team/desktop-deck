import DeckCore
import XCTest

final class TerminalHistoryTests: XCTestCase {
    func testRowsAndUnicodeCharacterLimits() {
        let history = TerminalHistory(rows: ["one", "", "ё🔧"])
        XCTAssertEqual(history.read(limit: 3).text, "\nё🔧")
        XCTAssertTrue(history.read(limit: 3).truncated)
        XCTAssertEqual(history.read(limit: 0).text, "🔧")
        XCTAssertEqual(history.read(limit: 7).text, "one\n\nё🔧")
        XCTAssertFalse(history.read(limit: 7).truncated)
        XCTAssertFalse(TerminalHistory(rows: [String]()).read(limit: 1).truncated)
    }

    func testMaximumAtLineBreakAndInsideRow() {
        let full = String(repeating: "a", count: 65_536)
        for rows in [[full], ["", full], ["x" + full], ["abcd", full, ""]] {
            let joined = rows.joined(separator: "\n")
            let result = TerminalHistory(rows: rows).read(limit: Int.max)
            XCTAssertEqual(result.text, String(joined.suffix(65_536)))
            XCTAssertEqual(result.truncated, joined.count > 65_536)
        }
    }
}
