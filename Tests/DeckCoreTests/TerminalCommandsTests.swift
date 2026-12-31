import XCTest
import DeckCore

final class TerminalCommandsTests: XCTestCase {
    func testRemoteShellBoundary() {
        let commands = TerminalCommands(id: UUID())
        for command in [TerminalCommands.probe, TerminalCommands.plain] {
            XCTAssertTrue(command.hasPrefix("exec /bin/sh -c '"))
            XCTAssertEqual(command.filter { $0 == "'" }.count, 2)
        }
        XCTAssertTrue(commands.attach.hasSuffix("new-session -A -s '\(commands.name)'"))
        XCTAssertEqual(commands.end, "exec env LC_ALL=C tmux -L desktop-deck kill-session -t '=\(commands.name)'")
    }

    func testOnlyMissingTargetOrMissingDeckSocketCountsAsEnded() {
        let commands = TerminalCommands(id: UUID())
        XCTAssertTrue(commands.isAlreadyEnded("can't find session: =\(commands.name)"))
        XCTAssertTrue(commands.isAlreadyEnded("can't find session: \(commands.name)"))
        XCTAssertTrue(commands.isAlreadyEnded("no server running on /tmp/tmux-1/desktop-deck"))
        XCTAssertTrue(commands.isAlreadyEnded("error connecting to /tmp/tmux-1/desktop-deck (No such file or directory)"))
        XCTAssertFalse(commands.isAlreadyEnded("can't find session: \(commands.name)-other"))
        XCTAssertFalse(commands.isAlreadyEnded("error connecting to /tmp/tmux-1/desktop-deck (Permission denied)"))
        XCTAssertFalse(commands.isAlreadyEnded("no server running on /tmp/tmux-1/other"))
        XCTAssertFalse(commands.isAlreadyEnded("no server running on /tmp/tmux-1/desktop-deck\nSSH failed"))
    }
}
