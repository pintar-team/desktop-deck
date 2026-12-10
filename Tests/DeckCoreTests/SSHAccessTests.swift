import XCTest
@testable import DeckCore

final class SSHAccessTests: XCTestCase {
    func testTransportFailureDoesNotRequestAPassphrase() {
        let issue = SSHIssue.classify("kex_exchange_identification: Connection closed by remote host")
        XCTAssertEqual(issue, .preAuth)
        XCTAssertEqual(issue?.transient, true)
        XCTAssertEqual(issue?.canUnlock, false)
        XCTAssertEqual(SSHIssue.classify("Connection reset by peer"), .network)
        XCTAssertEqual(SSHIssue.classify("Connection refused"), .refused)
        XCTAssertEqual(SSHIssue.classify("Connection timed out"), .timeout)
        XCTAssertEqual(SSHIssue.classify("Could not resolve hostname"), .resolution)
        XCTAssertNil(SSHIssue.classify("mkdir: Permission denied"))
        XCTAssertNil(SSHIssue.classify("Permission denied (password)."))
    }

    func testSpecificDiagnosticTakesPrecedenceOverDenialAndClose() {
        let denial = "Permission denied (publickey,keyboard-interactive).\nConnection closed by peer"
        XCTAssertEqual(SSHIssue.classify(denial), .denied)
        for (detail, expected) in [
            ("Host key verification failed.", SSHIssue.hostKey),
            ("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!", .hostKey),
            ("agent refused operation", .agentRefused),
            ("UNPROTECTED PRIVATE KEY FILE!", .keyPermissions),
            ("Too many authentication failures", .tooMany),
            ("Error connecting to agent", .agentUnavailable)
        ] {
            let issue = SSHIssue.classify(detail + "\n" + denial)
            XCTAssertEqual(issue, expected)
            XCTAssertEqual(issue?.canUnlock, false)
            XCTAssertEqual(issue?.transient, false)
        }
        XCTAssertEqual(SSHIssue.classify("incorrect passphrase supplied to decrypt private key"), .locked)
        XCTAssertEqual(SSHIssue.classify("no such identity: identity: No such file or directory"), .keyMissing)
        XCTAssertEqual(SSHIssue.classify("Load key: invalid format"), .invalidKey)
    }

    func testEffectiveIdentitySettings() {
        let home = URL(fileURLWithPath: "/home/test")
        let config = """
        identityfile ~/.ssh/custom key
        identityfile %d/.ssh/custom key
        identityfile ~/.ssh/missing
        identityfile ~/.ssh/custom.pub
        identityfile none
        identityfile relative
        identityagent none
        """
        let settings = SSHSettings(output: config, home: home, agent: nil) { $0.lastPathComponent != "missing" }
        XCTAssertEqual(settings.keys, [home.appendingPathComponent(".ssh/custom key")])
        XCTAssertFalse(settings.usesDefaultAgent)
        XCTAssertTrue(SSHSettings(output: "identityagent SSH_AUTH_SOCK", home: home, agent: nil) { _ in false }.usesDefaultAgent)
    }

    func testRetryScope() {
        let first = Profile(sshHost: "one.invalid"), second = Profile(sshHost: "two.invalid")
        let a = URL(fileURLWithPath: "/keys/a"), b = URL(fileURLWithPath: "/keys/b")
        let source = SSHRequest(profile: first, issue: .unloaded, keys: [a])
        let same = SSHRequest(profile: second, issue: .unloaded, keys: [a, b])
        let other = SSHRequest(profile: second, issue: .unloaded, keys: [b])
        XCTAssertTrue(same.matches(source, key: a))
        XCTAssertFalse(other.matches(source, key: a))
        XCTAssertFalse(other.matches(source, key: b))
        XCTAssertTrue(source.matches(source, key: b))
        XCTAssertTrue(SSHRequest(profile: first, issue: .denied, keys: [a]).matches(source, key: b))
    }

    func testBackgroundAuthenticationRemainsStrict() {
        for interactive in [true, false] {
            let arguments = Shell.sshArguments(Profile(sshHost: "example.invalid"), interactive: interactive)
            XCTAssertTrue(arguments.contains("BatchMode=yes"))
            XCTAssertTrue(arguments.contains("StrictHostKeyChecking=yes"))
            XCTAssertTrue(arguments.contains("UseKeychain=yes"))
        }
    }
}
