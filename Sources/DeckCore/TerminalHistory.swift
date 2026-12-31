/// MCP reads are character-limited. Walk backward over the lazy snapshot rows
/// so a small tail never needs to materialize the entire scrollback as text.
public struct TerminalHistory: Sendable {
    private static let maximum = 65_536
    private let tail: String
    private let clipped: Bool

    public init<Rows: BidirectionalCollection>(rows: Rows) where Rows.Element == String {
        var lines = [String]()
        var remaining = Self.maximum
        var truncated = false
        for line in rows.reversed() {
            if !lines.isEmpty { remaining -= 1 }
            if remaining < 0 { truncated = true; break }
            let suffix = line.suffix(remaining)
            lines.append(String(suffix))
            if suffix.startIndex != line.startIndex { truncated = true; break }
            remaining -= suffix.count
        }
        tail = lines.reversed().joined(separator: "\n")
        clipped = truncated
    }

    public func read(limit: Int) -> (text: String, truncated: Bool) {
        let suffix = tail.suffix(min(Self.maximum, max(1, limit)))
        return (String(suffix), clipped || suffix.startIndex != tail.startIndex)
    }
}
