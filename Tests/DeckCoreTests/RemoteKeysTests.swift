import XCTest
@testable import DeckCore

final class RemoteKeysTests: XCTestCase {
    let command: UInt32 = 0xffeb
    let shift: UInt32 = 0xffe1

    func testPhysicalAndMenuHoldsHaveIndependentLifetimes() {
        var keys = RemoteKeys()
        XCTAssertEqual(keys.flags([command], changed: command), [.key(command, true)])
        XCTAssertEqual(keys.hold(command, down: true), [])
        XCTAssertEqual(keys.flags([], changed: command), [])
        XCTAssertEqual(keys.hold(command, down: false), [.key(command, false)])
        XCTAssertEqual(keys.hold(command, down: true), [.key(command, true)])
        XCTAssertEqual(keys.flags([command], changed: command), [])
        XCTAssertEqual(keys.hold(command, down: false), [])
        XCTAssertEqual(keys.release(), [.key(command, false)])
        XCTAssertEqual(keys.release(), [])
    }

    func testMenuReleasesPhysicalKeysWithoutClearingExplicitHold() {
        var keys = RemoteKeys()
        _ = keys.hold(shift, down: true)
        _ = keys.flags([command], changed: command)
        _ = keys.down(51, symbols: [0xff08], repeatKey: false)
        XCTAssertEqual(keys.release(physicalOnly: true), [.key(0xff08, false), .key(command, false)])
        XCTAssertEqual(keys.pressed, [shift])
        XCTAssertEqual(keys.flags([command, shift], changed: shift), [])
        XCTAssertEqual(keys.release(), [.key(shift, false)])
    }

    func testCommandReleaseEndsOnlyItsOwnConsumedShortcuts() {
        var keys = RemoteKeys()
        _ = keys.down(0, symbols: [0x61], repeatKey: false)
        _ = keys.flags([command], changed: command)
        _ = keys.down(12, symbols: [0x71], repeatKey: false)
        XCTAssertEqual(keys.flags([]), [.key(0x71, false), .key(command, false)])
        XCTAssertEqual(keys.up(12), [])
        XCTAssertEqual(keys.down(12, symbols: [0x71], repeatKey: true), [])
        XCTAssertEqual(keys.up(0), [.key(0x61, false)])
        XCTAssertFalse(keys.humanActive)
    }

    func testMissedCommandReleaseReconciledBeforeBackspace() {
        var keys = RemoteKeys()
        _ = keys.flags([command], changed: command)
        XCTAssertEqual(keys.flags([]), [.key(command, false)])
        XCTAssertEqual(keys.down(51, symbols: [0xff08], repeatKey: false), [.key(0xff08, true)])
        XCTAssertEqual(keys.up(51), [.key(0xff08, false)])
        XCTAssertFalse(keys.humanActive)
    }

    func testLayoutChangeRepeatAndFreshPressAfterConsumedKeyUp() {
        var keys = RemoteKeys()
        let symbol: UInt32 = 0x06ca
        XCTAssertEqual(keys.down(12, symbols: [symbol], repeatKey: false), [.key(symbol, true)])
        XCTAssertEqual(keys.down(12, symbols: [0x71], repeatKey: true), [.key(symbol, true)])
        XCTAssertEqual(keys.down(12, symbols: [0x71], repeatKey: false), [.key(symbol, false), .key(0x71, true)])
        XCTAssertEqual(keys.up(12), [.key(0x71, false)])
        XCTAssertEqual(keys.up(12), [])
    }

    func testRevisionBoundaryDropsLateKeyUpAndRepeat() {
        var keys = RemoteKeys()
        _ = keys.down(0, symbols: [0x61], repeatKey: false)
        _ = keys.flags([shift], changed: shift)
        XCTAssertEqual(keys.release(), [.key(0x61, false), .key(shift, false)])
        XCTAssertEqual(keys.up(0), [])
        XCTAssertEqual(keys.down(0, symbols: [0x61], repeatKey: true), [])
        XCTAssertEqual(keys.flags([shift]), [])
        XCTAssertFalse(keys.humanActive)
    }

    func testRejectedBatchDoesNotConsumeReleaseCapacity() {
        var queue = VNCEventQueue(capacity: 4)
        XCTAssertTrue(queue.append([.key(command, true), .pointer(8, 8, 1)]))
        XCTAssertFalse(queue.append([.key(shift, true), .key(shift, false)]))
        XCTAssertFalse(queue.append([.refresh(1)]))
        XCTAssertTrue(queue.append([.key(command, false), .pointer(8, 8, 0)]))
        XCTAssertEqual(queue.drain(), [.key(command, true), .pointer(8, 8, 1), .key(command, false), .pointer(8, 8, 0)])
    }

    func testQueueTracksHeldKeysAcrossDrainAndCoalescedPointerMoves() {
        var queue = VNCEventQueue(capacity: 3)
        XCTAssertTrue(queue.append([.key(command, true)]))
        XCTAssertEqual(queue.drain(), [.key(command, true)])
        XCTAssertTrue(queue.append([.pointer(1, 1, 1)]))
        XCTAssertTrue(queue.append([.pointer(2, 2, 1)]))
        XCTAssertFalse(queue.append([.quality(1, 1)]))
        XCTAssertTrue(queue.append([.pointer(2, 2, 0), .key(command, false)]))
        XCTAssertEqual(queue.drain(), [.pointer(2, 2, 1), .pointer(2, 2, 0), .key(command, false)])
    }

    func testDisconnectBalancesOnlySentInputOnOldTransport() {
        var sent = VNCInputState()
        sent.record(.key(command, true))
        sent.record(.key(0x61, true))
        sent.record(.key(0x61, false))
        sent.record(.pointer(2, 3, 1))
        XCTAssertEqual(sent.releases, [.key(command, false), .pointer(2, 3, 0)])
        XCTAssertTrue(VNCInputState().releases.isEmpty)
    }
}
