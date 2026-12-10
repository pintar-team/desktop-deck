import Foundation

/// Only classify diagnostics from an SSH client, never arbitrary terminal output.
public enum SSHIssue: String, LocalizedError, Sendable {
    case hostKey, agentRefused, agentUnavailable, keyPermissions, invalidKey, keyMissing
    case locked, unloaded, denied, rejected, tooMany, preAuth, network, configuration
    case inspection, loaded, customAgent, noLocalFile, timeout, refused, resolution

    public var canUnlock: Bool {
        switch self {
        case .locked, .unloaded, .denied, .keyMissing, .rejected, .invalidKey, .inspection, .loaded, .noLocalFile: true
        default: false
        }
    }

    public var transient: Bool { [.network, .preAuth, .timeout, .refused, .resolution].contains(self) }

    public var errorDescription: String? {
        switch self {
        case .hostKey: "SSH host key verification failed. Verify the server identity in your SSH setup."
        case .agentRefused: "SSH agent refused signing. Check the agent or security key."
        case .agentUnavailable: "SSH agent unavailable. Check your agent and IdentityAgent setting."
        case .keyPermissions: "SSH key permissions are too open. Check the key’s access permissions."
        case .invalidKey: "SSH could not read this identity. Check the key file and its format."
        case .keyMissing: "No local SSH identity file found. Choose a key or check IdentityFile."
        case .locked: "SSH key requires a passphrase."
        case .unloaded: "SSH key not loaded in the agent. Unlock it or check the account."
        case .denied: "SSH public key authentication failed. Check the account and key."
        case .rejected: "SSH login failed with a loaded key. Check the account and authorized keys."
        case .tooMany: "Too many SSH identities offered. Check IdentityFile and IdentitiesOnly."
        case .preAuth: "SSH connection closed during key exchange, before authentication."
        case .network: "SSH transport interrupted. Check the network and server."
        case .inspection: "Checking local SSH identities…"
        case .loaded: "Configured SSH key loaded in the agent."
        case .noLocalFile: "The agent has identities, but no configured local key file was found."
        case .customAgent: "This profile disables the default agent or uses another one. Check IdentityAgent."
        case .timeout: "SSH connection timed out."
        case .refused: "SSH connection refused. Check the server and port."
        case .resolution: "SSH could not resolve the host name."
        case .configuration: "SSH configuration error. Check your local SSH settings."
        }
    }

    public static func classify(_ text: String) -> Self? {
        let s = text.lowercased()
        func has(_ terms: String...) -> Bool { terms.contains { s.contains($0) } }
        if has("host key verification failed", "identification has changed", "host key is known for", "host key has changed") { return .hostKey }
        if has("bad permissions", "unprotected private key file") { return .keyPermissions }
        if has("agent refused operation", "signing failed for") { return .agentRefused }
        if has("could not open a connection to your authentication agent", "error connecting to agent") { return .agentUnavailable }
        if has("too many authentication failures") { return .tooMany }
        if has("incorrect passphrase", "passphrase required", "encrypted private key") { return .locked }
        if has("no such identity", "identity file") && has("no such file", "not accessible") { return .keyMissing }
        if has("load key") && has("invalid format", "error in libcrypto", "permission denied") { return .invalidKey }
        if has("permission denied (", "no supported authentication methods") && has("publickey") { return .denied }
        if has("permission denied") { return nil }
        if has("bad configuration option", "terminating, 1 bad configuration", "invalid format in line") { return .configuration }
        if has("kex_exchange_identification", "ssh_exchange_identification", "banner exchange", "during banner exchange") { return .preAuth }
        if has("operation timed out", "connection timed out", "ssh command exceeded") { return .timeout }
        if has("connection refused") { return .refused }
        if has("temporary failure in name resolution", "could not resolve hostname") { return .resolution }
        if has("network is unreachable", "no route to host", "connection reset by", "connection closed by", "broken pipe") { return .network }
        return nil
    }
}

public struct SSHSettings: Sendable {
    public let keys: [URL]
    public let usesDefaultAgent: Bool
    public init(output: String, home: URL, agent: String?, isFile: (URL) -> Bool) {
        var files = [URL]()
        var useAgent = true
        for line in output.split(separator: "\n") {
            let pair = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard pair.count == 2 else { continue }
            let value = String(pair[1])
            if pair[0] == "identityagent" {
                useAgent = value == "SSH_AUTH_SOCK" || value == agent
            }
            guard pair[0] == "identityfile", value != "none" else { continue }
            let path = value.replacingOccurrences(of: "%d", with: home.path)
            let url: URL
            if path.hasPrefix("~/") { url = home.appendingPathComponent(String(path.dropFirst(2))) }
            else if path.hasPrefix("/") { url = URL(fileURLWithPath: path) }
            else { continue }
            let key = url.standardizedFileURL
            if key.pathExtension != "pub", !files.contains(key), isFile(key) { files.append(key) }
        }
        keys = files
        usesDefaultAgent = useAgent
    }
}

/// A pending request lives only as long as the failed connection attempt.
public struct SSHRequest: Identifiable, Sendable {
    public let id = UUID()
    public let profile: Profile
    public let issue: SSHIssue
    public let keys: [URL]
    public let manual: Bool
    public init(profile: Profile, issue: SSHIssue, keys: [URL], manual: Bool = false) {
        self.manual = manual
        self.profile = profile
        self.issue = issue
        self.keys = keys
    }
    public func matches(_ source: SSHRequest, key: URL) -> Bool {
        id == source.id || (keys.contains(key) && source.keys.contains(key)) ||
            (profile.hasSameSSHConnection(as: source.profile) && keys == source.keys)
    }
}
