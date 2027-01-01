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

    public var probe: String {
        Self.sh("""
        if command -v tmux >/dev/null 2>&1; then
          echo DECK_TMUX
          if [ -z "$PI_FORCE_IMAGE_PROTOCOL" ]; then
            tmux -L desktop-deck display-message -p "DECK_GRAPHICS #{version} #{sixel_support}" 2>/dev/null ||
              echo "DECK_GRAPHICS $(tmux -V 2>/dev/null)"
          fi
          tmux -L desktop-deck display-message -p -t "=\(name):" "DECK_SIZE #{session_name} \(SharedTerminalSize.format)" 2>/dev/null || :
        fi
        """)
    }

    public func sharedSize(in output: String) -> SharedTerminalSize? {
        let prefix = "DECK_SIZE \(name) "
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return SharedTerminalSize(String(line.dropFirst(prefix.count)))
    }

    // SwiftTerm accepts direct Kitty images. SSH only forwards TERM by default,
    // so advertise the protocol in the new shell, leaving explicit choices alone.
    public static let plain = sh("""
    if [ -z "$PI_FORCE_IMAGE_PROTOCOL" ]; then export PI_FORCE_IMAGE_PROTOCOL=kitty; fi
    if [ -n "$SHELL" ]; then exec "$SHELL" -l; else exec /bin/sh -l; fi
    """)

    // tmux 3.4 can draw SIXEL but rejects the graphics geometry query used
    // by Pi. Prefer a server's explicit build flag. Older servers and a first
    // launch without a running server only provide a version string.
    static func supportsSixel(_ output: String) -> Bool {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("DECK_GRAPHICS ") })
        else { return false }
        var fields = line.split(separator: " ").dropFirst()
        if fields.first == "tmux" { fields = fields.dropFirst() }
        guard let version = fields.first, fields.count <= 2 else { return false }
        if fields.count == 2 { return fields.last == "1" }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1].prefix(while: \.isNumber))
        else { return false }
        return major > 3 || (major == 3 && minor >= 4)
    }

    public func attach(after probe: String) -> String {
        // -T describes only this client. -e applies only to a newly created
        // session, never to an existing pane or the server's global environment.
        let sixel = Self.supportsSixel(probe)
        let client = sixel ? " -T sixel" : ""
        let environment = sixel ? " -e PI_FORCE_IMAGE_PROTOCOL=sixel" : ""
        return "exec tmux -L desktop-deck" + client + " new-session -A -s " + Shell.quote(name) + environment
            + " ';' set-option -oq -t " + Shell.quote("=" + name + ":") + " mouse on"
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
