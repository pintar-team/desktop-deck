import XCTest
import DeckCore

final class TerminalCommandsTests: XCTestCase {
    func testRemoteShellBoundary() {
        let commands = TerminalCommands(id: UUID())
        for command in [commands.probe, TerminalCommands.plain] {
            XCTAssertTrue(command.hasPrefix("exec /bin/sh -c '"))
            XCTAssertEqual(command.filter { $0 == "'" }.count, 2)
        }
        XCTAssertTrue(commands.attach.contains("new-session -A -s '\(commands.name)'"))
        XCTAssertTrue(commands.attach.hasSuffix("';' set-option -oq -t '=\(commands.name):' mouse on"))
        XCTAssertFalse(commands.attach.contains("-g"))
        XCTAssertEqual(commands.end, "exec env LC_ALL=C tmux -L desktop-deck kill-session -t '=\(commands.name)'")
    }

    func testProbeAcceptsOnlyTheExactAttachedWindow() {
        let commands = TerminalCommands(id: UUID())
        let prefix = "DECK_SIZE \(commands.name)"
        XCTAssertTrue(commands.probe.contains("=\(commands.name):"))
        XCTAssertNil(commands.sharedSize(in: "\(prefix)-other 1:80:24:on"))
        XCTAssertNil(commands.sharedSize(in: "\(prefix) 0:80:24:on"))
        XCTAssertEqual(commands.sharedSize(in: "DECK_TMUX\n\(prefix) 1:140:48:on\n")?.rows, 49)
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
