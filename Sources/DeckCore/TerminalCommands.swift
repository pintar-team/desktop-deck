import Foundation

/// ssh passes the remote command to the account's login shell, which can be fish.
/// Keep that outer command to exec and arguments, with any shell syntax inside sh.
public struct TerminalCommands {
    public let name: String

    public init(id: UUID) {
        name = "deck-" + id.uuidString.lowercased()
    }

    private static func sh(_ script: String) -> String {
        "exec /bin/sh -c " + Shell.quote(script)
    }

    public static let probe = sh("if command -v tmux >/dev/null 2>&1; then printf DECK_TMUX; fi")
    public static let plain = sh(#"if [ -n "$SHELL" ]; then exec "$SHELL" -l; else exec /bin/sh -l; fi"#)

    public var attach: String {
        "exec tmux -L desktop-deck new-session -A -s " + Shell.quote(name)
    }

    public var end: String {
        "exec env LC_ALL=C tmux -L desktop-deck kill-session -t " + Shell.quote("=" + name)
    }

    public func isAlreadyEnded(_ message: String) -> Bool {
        guard !message.contains(where: \.isNewline) else { return false }
        return message == "can't find session: \(name)" || message == "can't find session: =\(name)"
            || (message.hasPrefix("no server running on ") && message.hasSuffix("/desktop-deck"))
            || (message.hasPrefix("error connecting to ") && message.hasSuffix("/desktop-deck (No such file or directory)"))
    }
}
