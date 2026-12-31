import Foundation
import XCTest
import DeckCore

final class ServerTerminalsTests: XCTestCase {
    private func parse(_ body: String) throws -> ServerTerminals {
        try ServerTerminals.parse("login banner\nDECK_TMUX_BEGIN\nDECK_SOCKET desktop-deck\n" + body + "\nDECK_TMUX_END\n")
    }

    private func row(_ name: String, pid: Int = 51, created: Int = 900) -> String {
        "DECK_ROW\t\(pid)\t$4\t\(created)\t2\tsh\twork space\t\(name)"
    }

    func testListAndDeduplicateOnlyWithinSameServer() throws {
        let local = UUID(), line = row(TerminalCommands(id: local).name)
        let result = try parse([line, line, "DECK_SOCKET default", line].joined(separator: "\n"))
        XCTAssertEqual(result.sessions.count, 2)
        XCTAssertEqual(result.sessions[0].deckID, local)
        XCTAssertNil(result.sessions[1].deckID)
        XCTAssertEqual(result.sessions.first?.clients, 2)
        XCTAssertEqual(result.sessions.first?.directory, "work space")
        XCTAssertTrue(ServerTerminals.discover.contains("tmux -u -L"))
    }

    func testAttachIsExactAndNeverRunsDisplayText() throws {
        let original = try XCTUnwrap(parse(row("strange ' session")).sessions.first)
        let command = original.id.attach
        XCTAssertTrue(command.contains("attach-session -E -t"))
        for forbidden in ["strange", "new-session", " -d ", " -r ", "kill-session"] {
            XCTAssertFalse(command.contains(forbidden))
        }
        let restored = try JSONDecoder().decode(ServerTerminalID.self, from: JSONEncoder().encode(original.id))
        XCTAssertEqual(restored, original.id)
        XCTAssertNotEqual(restored, try parse(row("same", pid: 52)).sessions.first?.id)
        XCTAssertNotEqual(restored, try parse(row("same", created: 901)).sessions.first?.id)
        XCTAssertEqual(restored, try parse(row("renamed")).sessions.first?.id)
    }

    func testUnavailableEmptyAndPartialServers() throws {
        XCTAssertFalse(try ServerTerminals.parse("DECK_NO_TMUX\n").available)
        let empty = try parse("no server running on /tmp/example/desktop-deck\nDECK_LIST_FAILED")
        XCTAssertTrue(empty.available)
        XCTAssertTrue(empty.sessions.isEmpty && empty.unavailableSockets.isEmpty)
        let partial = try parse(row("test") + "\nDECK_SOCKET default\nPermission denied\nDECK_LIST_FAILED")
        XCTAssertEqual(partial.sessions.count, 1)
        XCTAssertEqual(partial.unavailableSockets, ["default"])
        XCTAssertThrowsError(try parse("DECK_ROW_51_$4_900_2_sh_work_term"))
        XCTAssertThrowsError(try ServerTerminals.parse("DECK_TMUX_BEGIN\n"))
        XCTAssertThrowsError(try parse("DECK_ROW\t1\tbad\t7\t1\tsh\twork\tterm"))
    }

    func testMissingTmuxProbeNeverStartsShell() throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ServerTerminals.discover]
        process.environment = ["PATH": "/dev/null"]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertFalse(try ServerTerminals.parse(output).available)
    }
}
