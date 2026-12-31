import Foundation

/// A session number is unique only for the life of a particular tmux server.
/// Never use the display name, path or process text to construct commands.
public struct ServerTerminalID: Codable, Hashable, Sendable {
    public enum Socket: String, Codable, Sendable { case deck = "desktop-deck", standard = "default" }
    public let socket: Socket
    public let pid, number, created: UInt64

    public var key: String { "\(socket.rawValue):\(pid):\(number):\(created)" }

    public var attach: String {
        // Check the server and creation time inside tmux. A vanished target
        // must never become a different session after a server restart.
        let target = "$\(number)"
        let check = "#{==:#{pid}/#{session_created}/#{session_id},\(pid)/\(created)/\(target)}"
        let action = "attach-session -E -t '\(target)'"
        return "exec tmux -L \(socket.rawValue) if-shell -F -t " + Shell.quote(target + ":")
            + " " + Shell.quote(check) + " " + Shell.quote(action)
    }
}

/// tmux reports the window without its status lines. An SSH PTY includes them.
public struct SharedTerminalSize: Equatable, Sendable {
    static let format = "#{session_attached}:#{window_width}:#{window_height}:#{status}"
    public let columns: Int
    public let rows: Int

    public init?(_ value: String) {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, let clients = Int(fields[0]), clients > 0,
              let width = Int(fields[1]), (2...1000).contains(width),
              let height = Int(fields[2]), (1...500).contains(height) else { return nil }
        let status: Int
        switch fields[3] {
        case "on": status = 1
        case "off": status = 0
        default:
            guard let count = Int(fields[3]), (0...5).contains(count) else { return nil }
            status = count
        }
        guard width * (height + status) <= 150_000 else { return nil }
        columns = width
        rows = height + status
    }
}

public struct ServerTerminal: Identifiable, Sendable {
    public let id: ServerTerminalID
    public let clients: Int
    public let sharedSize: SharedTerminalSize?
    public let command, directory, name: String
    public var deckID: UUID? {
        guard id.socket == .deck, name.hasPrefix("deck-"), let uuid = UUID(uuidString: String(name.dropFirst(5))),
              TerminalCommands(id: uuid).name == name else { return nil }
        return uuid
    }
    public var label: String {
        if let deckID { return "Deck · " + deckID.uuidString.prefix(8) }
        return name
    }
}

public struct ServerTerminals: Sendable {
    public let available: Bool
    public let sessions: [ServerTerminal]
    public let unavailableSockets: [String]

    public static let discover: String = {
        let format = ["#{pid}", "#{session_id}", "#{session_created}", SharedTerminalSize.format,
                      "#{q:pane_current_command}", "#{b:pane_current_path}", "#{session_name}"].joined(separator: "\t")
        return "exec /bin/sh -c " + Shell.quote("""
        if ! command -v tmux >/dev/null 2>&1; then echo DECK_NO_TMUX; exit 0; fi
        echo DECK_TMUX_BEGIN
        for socket in desktop-deck default; do
          echo "DECK_SOCKET $socket"
          LC_ALL=C tmux -u -L "$socket" list-sessions -F "DECK_ROW\t\(format)" 2>&1 || echo DECK_LIST_FAILED
        done
        echo DECK_TMUX_END
        """)
    }()

    public static func parse(_ output: String) throws -> Self {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        if lines.contains("DECK_NO_TMUX") { return Self(available: false, sessions: [], unavailableSockets: []) }
        guard let start = lines.firstIndex(of: "DECK_TMUX_BEGIN"), let end = lines.lastIndex(of: "DECK_TMUX_END"),
              start < end else { throw DeckError("Incomplete terminal list. Refresh and try again.") }
        var rows = [ServerTerminal](), seen = Set<ServerTerminalID>(), failed = [String]()
        var socket: ServerTerminalID.Socket?
        var missing = false
        for line in lines[lines.index(after: start)..<end] {
            let header = "DECK_SOCKET "
            if line.hasPrefix(header) {
                socket = .init(rawValue: String(line.dropFirst(header.count)))
                missing = false
                continue
            }
            guard let socket else { continue }
            if line == "DECK_LIST_FAILED" {
                if !missing { failed.append(socket.rawValue) }
                continue
            }
            if (line.hasPrefix("no server running on ") && line.hasSuffix("/" + socket.rawValue))
                || (line.hasPrefix("error connecting to ") && line.hasSuffix("/\(socket.rawValue) (No such file or directory)")) {
                missing = true
                continue
            }
            guard line.hasPrefix("DECK_ROW") else { continue }
            let f = line.split(separator: "\t", maxSplits: 7, omittingEmptySubsequences: false)
            guard f.count == 8, f[0] == "DECK_ROW", let pid = UInt64(f[1]), pid > 0, f[2].first == "$",
                  let number = UInt64(f[2].dropFirst()), let created = UInt64(f[3]), created > 0,
                  let clients = Int(f[4].prefix { $0 != ":" }), clients >= 0 else { throw DeckError("Invalid tmux session list") }
            let id = ServerTerminalID(socket: socket, pid: pid, number: number, created: created)
            guard seen.insert(id).inserted else { continue }
            func clean(_ value: Substring) -> String {
                String(String.UnicodeScalarView(value.prefix(128).unicodeScalars.filter {
                    !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
                }))
            }
            rows.append(ServerTerminal(id: id, clients: clients,
                                     sharedSize: SharedTerminalSize(String(f[4])), command: clean(f[5]), directory: clean(f[6]), name: clean(f[7])))
        }
        return Self(available: true, sessions: rows, unavailableSockets: failed)
    }
}
