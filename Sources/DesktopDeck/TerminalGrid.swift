import SwiftUI
import DeckCore

/// The monitor reads the existing emulators. Only the focused terminal has
/// a native input view, so adding previews cannot resize a shared PTY.
struct TerminalGrid<Actions: View>: View {
    @ObservedObject var model: WorkspaceModel
    let connection: DesktopSession?
    var filter = ""
    @ViewBuilder let actions: (DesktopSession, TerminalTab) -> Actions
    @AppStorage("terminalGridColumns") private var columns = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Item: Identifiable {
        let session: DesktopSession
        let tab: TerminalTab?
        let number: Int
        var id: UUID { tab?.id ?? session.id }
    }

    private var items: [Item] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessions = connection.map { [$0] } ?? model.visible
        var result = [Item]()
        for session in sessions {
            for (index, tab) in session.terminals.enumerated() {
                if query.isEmpty || session.profile.name.localizedCaseInsensitiveContains(query)
                    || tab.label(number: index + 1).localizedCaseInsensitiveContains(query) {
                    result.append(Item(session: session, tab: tab, number: index + 1))
                }
            }
        }
        if let connection { result.append(Item(session: connection, tab: nil, number: 0)) }
        return result
    }

    var body: some View {
        let cards = items
        GeometryReader { geo in
            let layout = TerminalGridLayout(count: cards.count, width: geo.size.width,
                                            height: geo.size.height, preference: columns)
            if cards.isEmpty {
                ContentUnavailableView {
                    Label(filter.isEmpty ? "No open terminals" : "No matching terminals", systemImage: "terminal")
                } actions: {
                    Button("Show connections") { model.setViewMode(.overview) }
                }
            } else {
                ScrollViewReader { reader in
                    ContinuousGrid(columns: layout.columns) {
                        ForEach(cards) { card in
                            Group {
                                if let tab = card.tab {
                                    TerminalCard(tab: tab, session: card.session, number: card.number,
                                                 showOwner: connection == nil,
                                                 selected: model.focused === card.session && card.session.selectedTerminal == tab.id) {
                                        model.selectTerminal(tab.id, in: card.session)
                                    }
                                    .contextMenu { actions(card.session, tab) }
                                } else {
                                    newTerminal(card.session)
                                }
                            }
                            .id(card.id)
                            .frame(height: layout.height)
                            .clipped()
                        }
                    }
                    .onAppear {
                        if let id = model.focused?.selectedTerminal { reader.scrollTo(id) }
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: layout.columns)
                }
            }
        }
        .background(DeckTheme.background)
    }

    private func newTerminal(_ s: DesktopSession) -> some View {
        Button { _ = model.openTerminal(s) } label: {
            VStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 19, weight: .medium))
                Text("New terminal").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(s.tint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(s.tint.opacity(0.055))
            .overlay(Rectangle().strokeBorder(s.tint.opacity(0.4), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New terminal · ⌘T")
    }
}

private struct TerminalCard: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var session: DesktopSession
    let number: Int
    let showOwner: Bool
    let selected: Bool
    let open: () -> Void
    @State private var hovering = false
    @State private var visible = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        let tint = session.tint
        let label = tab.label(number: number)
        let oldTarget = !tab.profile.hasSameTerminalConnection(as: session.profile)
        let badge = TileChrome.TerminalBadge(
            title: showOwner ? "\(session.profile.name) · \(label)" : label,
            indicator: tab.connection.indicator, status: tab.status, shared: tab.serverTarget != nil,
            previousHost: oldTarget ? tab.profile.sshHost : nil)
        Button(action: open) {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    if visible {
                        TerminalPreview(tab: tab, tint: tint, detailWidth: Int(geo.size.width * scale))
                            .opacity(tab.isOnline ? 1 : 0.5)
                    }
                    TileChrome(session: session, emphasized: selected, gridReorder: false,
                               open: open, terminal: badge)
                        .allowsHitTesting(false)
                    if hovering && !selected {
                        Rectangle().strokeBorder(tint.opacity(0.85), lineWidth: 1)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .onHover { hovering = $0 }
        .disabled(tab.isEnding)
        .accessibilityLabel("Open \(session.profile.name), \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(session.profile.name) · \(label) · \(tab.status)")
    }
}

struct TerminalColumns: View {
    @AppStorage("terminalGridColumns") private var columns = 0
    var body: some View {
        Menu {
            Picker("Terminal layout", selection: $columns) {
                Text("Auto").tag(0)
                Text("Fit all").tag(-1)
                ForEach(2...5, id: \.self) { Text("\($0) columns").tag($0) }
            }
        } label: {
            Image(systemName: "rectangle.3.group").frame(width: 23, height: 22)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Terminal grid layout")
    }
}
