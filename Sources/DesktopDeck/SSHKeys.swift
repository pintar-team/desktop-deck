import Foundation
import DeckCore

struct SSHFailure: LocalizedError {
    let issue: SSHIssue
    let request: SSHRequest?
    var errorDescription: String? { issue.errorDescription }

    private init(_ issue: SSHIssue, profile: Profile, keys: [URL] = []) {
        self.issue = issue
        request = issue.canUnlock ? SSHRequest(profile: profile, issue: issue, keys: keys) : nil
    }

    /// Do not make a second network connection to diagnose a failed login.
    static func diagnose(_ issue: SSHIssue, profile: Profile) async throws -> Self {
        guard issue.canUnlock else { return Self(issue, profile: profile) }
        let args = ["-G"] + Commands.arguments(profile) + ["--", profile.sshHost]
        guard let config = try? await Commands.run("/usr/bin/ssh", args, timeout: 3), config.status == 0 else {
            try Task.checkCancellation()
            return Self(.configuration, profile: profile)
        }
        return try await assess(issue, profile: profile, configuration: config.output)
    }

    static func assess(_ issue: SSHIssue, profile: Profile, configuration: String) async throws -> Self {
        let settings = SSHSettings(output: configuration, home: FileManager.default.homeDirectoryForCurrentUser,
                                   agent: ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], isFile: SSHIdentity.isKeyFile)
        guard settings.usesDefaultAgent else { return Self(.customAgent, profile: profile) }
        guard let agent = try? await Commands.run("/usr/bin/ssh-add", ["-l"], timeout: 3),
              agent.status == 0 || agent.status == 1 else {
            try Task.checkCancellation()
            return Self(.agentUnavailable, profile: profile)
        }
        var keys = settings.keys
        var result = issue
        if issue == .denied || issue == .inspection {
            if keys.isEmpty { result = agent.status == 0 ? .denied : .keyMissing }
            else if agent.status == 1 { result = .unloaded }
            else {
                // ssh-keygen -l prints the public fingerprint. Never capture private key data.
                let loaded = fingerprints(agent.output)
                var pending = [URL]()
                for key in keys.prefix(6) {
                    try Task.checkCancellation()
                    guard let info = try? await Commands.run("/usr/bin/ssh-keygen", ["-l", "-f", key.path], timeout: 1),
                          info.status == 0, !fingerprints(info.output).isDisjoint(with: loaded) else {
                        pending.append(key)
                        continue
                    }
                }
                pending += keys.dropFirst(6)
                result = pending.isEmpty ? .rejected : .unloaded
                if !pending.isEmpty { keys = pending }
            }
        }
        try Task.checkCancellation()
        if issue == .inspection {
            if result == .rejected { result = .loaded }
            if result == .denied { result = .noLocalFile }
        }
        return Self(result, profile: profile, keys: keys)
    }

    private static func fingerprints(_ output: String) -> Set<Substring> {
        Set(output.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("SHA256:") })
    }
}

/// A manually chosen file is scoped to the current process and the exact local profile/endpoint.
final class SSHIdentity: @unchecked Sendable {
    static let shared = SSHIdentity()
    private let lock = NSLock()
    private var choices: [UUID: (Profile, URL)] = [:]

    static func isKeyFile(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension != "pub",
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey])
        else { return false }
        return info.isRegularFile == true && info.isReadable == true && (1...1_048_576).contains(info.fileSize ?? 0)
    }

    func choose(_ url: URL, for profile: Profile) {
        lock.withLock { choices[profile.id] = (profile, url) }
    }
    func forget(_ id: UUID) {
        lock.withLock { choices[id] = nil }
    }
    func key(for profile: Profile) -> URL? {
        lock.withLock {
            guard let (saved, key) = choices[profile.id], saved.hasSameSSHConnection(as: profile) else { return nil }
            return key
        }
    }
}

extension Commands {
    static func arguments(_ profile: Profile, interactive: Bool = false) -> [String] {
        let identity = SSHIdentity.shared.key(for: profile).map { ["-i", $0.path] } ?? []
        return Shell.sshArguments(profile, interactive: interactive) + identity
    }

    static func unlock(_ key: URL, passphrase: String, remember: Bool) async throws {
        guard SSHIdentity.isKeyFile(key) else { throw DeckError("Select a readable private key file.") }
        guard passphrase.utf8.count <= 1023, !passphrase.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw DeckError("Enter a single passphrase of up to 1023 bytes.")
        }
        let job = Task.detached {
            let process = Process(), input = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
            process.arguments = (remember ? ["--apple-use-keychain"] : []) + [key.path]
            var env = ProcessInfo.processInfo.environment
            env["SSH_ASKPASS_REQUIRE"] = "never"
            env.removeValue(forKey: "SSH_ASKPASS")
            env.removeValue(forKey: "DISPLAY")
            env.removeValue(forKey: "APPLE_SSH_ADD_BEHAVIOR")
            process.environment = env
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            // Write one bounded line before launch. EOF ends a bad attempt without another prompt.
            try input.fileHandleForWriting.write(contentsOf: Data((passphrase + "\n").utf8))
            try input.fileHandleForWriting.close()
            try Task.checkCancellation()
            try process.run()
            defer { stopOwned(process) }
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw DeckError("SSH agent timed out.") }
                try await Task.sleep(for: .milliseconds(40))
            }
            switch process.terminationStatus {
            case 0: return
            case 2: throw SSHIssue.agentUnavailable
            default: throw DeckError("Couldn’t load the key. Check the passphrase, key file and permissions.")
            }
        }
        try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
}
