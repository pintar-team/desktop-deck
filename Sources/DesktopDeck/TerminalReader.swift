import DeckCore
import SwiftTerm

struct TerminalRead: Sendable {
    let text: String
    let truncated: Bool
    let cursor: Int
    let columns: Int
    let rows: Int
}

// Serialize concurrent reads per tab off the UI thread. A terminal snapshot
// copies every cell, so keep only the bounded text keyed by the revision sampled before each read.
actor TerminalReader {
    private struct Key: Equatable {
        let source: ObjectIdentifier
        let generation: Int, cursor: Int, columns: Int, rows: Int
    }
    private var cache: (key: Key, history: TerminalHistory)?

    func read(_ view: DeckTerminalView, generation: Int, cursor: Int, limit: Int) -> TerminalRead {
        let size = view.terminalDimensions
        let key = Key(source: ObjectIdentifier(view), generation: generation, cursor: cursor, columns: size.cols, rows: size.rows)
        let history: TerminalHistory
        if let cache, cache.key == key {
            history = cache.history
        } else {
            let snapshot = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 1000))
            history = TerminalHistory(rows: (snapshot?.rows ?? []).lazy.map(\.text))
            cache = (key, history)
        }
        let result = history.read(limit: limit)
        return TerminalRead(text: result.text, truncated: result.truncated, cursor: cursor, columns: size.cols, rows: size.rows)
    }
}
