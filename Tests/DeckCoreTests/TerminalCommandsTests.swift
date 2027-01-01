import XCTest
import DeckCore

final class TerminalCommandsTests: XCTestCase {
    func testRemoteShellBoundary() {
        let commands = TerminalCommands(id: UUID())
        for command in [commands.probe, TerminalCommands.plain] {
            XCTAssertTrue(command.hasPrefix("exec /bin/sh -c '"))
            XCTAssertEqual(command.filter { $0 == "'" }.count, 2)
        }
        let attach = commands.attach(after: "DECK_TMUX")
        XCTAssertTrue(attach.contains("new-session -A -s '\(commands.name)'"))
        XCTAssertTrue(attach.hasSuffix("';' set-option -oq -t '=\(commands.name):' mouse on"))
        XCTAssertFalse(attach.contains("-g"))
        XCTAssertEqual(commands.end, "exec env LC_ALL=C tmux -L desktop-deck kill-session -t '=\(commands.name)'")
    }

    func testImageProtocolsRespectTransportAndServerSupport() {
        let commands = TerminalCommands(id: UUID())
        XCTAssertTrue(TerminalCommands.plain.contains("PI_FORCE_IMAGE_PROTOCOL=kitty"))
        for flag in ["3.4 ", "tmux 3.4", "3.5a", "3.6 1", "next-4.0 1"] {
            let command = commands.attach(after: "banner\nDECK_TMUX\nDECK_GRAPHICS \(flag)\n")
            XCTAssertTrue(command.contains(" -T sixel new-session -A "), flag)
            XCTAssertTrue(command.contains(" -e PI_FORCE_IMAGE_PROTOCOL=sixel "), flag)
            XCTAssertFalse(command.contains("passthrough"))
            XCTAssertFalse(command.contains(" -g"))
        }
        for flag in ["", "3.3a", "tmux 2.9", "3.4 0", "3.6 0", "3.5 invalid", "3.4 1 extra", "unknown"] {
            let command = commands.attach(after: "DECK_GRAPHICS \(flag)")
            XCTAssertFalse(command.contains("sixel"), flag)
            XCTAssertTrue(command.hasPrefix("exec tmux -L desktop-deck new-session -A"))
        }
    }

    func testGraphicsNegotiationIsScopedToNewShells() {
        let commands = TerminalCommands(id: UUID())
        XCTAssertTrue(commands.probe.contains("if [ -z \"$PI_FORCE_IMAGE_PROTOCOL\" ]"))
        XCTAssertTrue(TerminalCommands.plain.contains("if [ -z \"$PI_FORCE_IMAGE_PROTOCOL\" ]"))
        XCTAssertFalse(commands.attach(after: "DECK_TMUX\nbanner DECK_GRAPHICS 3.4").contains("sixel"))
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
