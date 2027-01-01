import SwiftUI
import DeckCore

extension Commands {
    static func serverTerminals(_ profile: Profile) async throws -> ServerTerminals {
        guard profile.usesSSH else { throw DeckError("SSH not configured") }
        return try ServerTerminals.parse(await ssh(profile, ServerTerminals.discover, timeout: 12))
    }
}

extension ServerTerminals {
    func availabilityMessage(for id: ServerTerminalID) -> String {
        if !available { return "tmux unavailable. Plain SSH cannot reattach to this session." }
        if unavailableSockets.contains(id.socket.rawValue) { return "Cannot access the tmux server." }
        return "Session ended. Choose another server terminal."
    }
}

@MainActor extension DesktopSession {
    func localTerminal(for row: ServerTerminal) -> TerminalTab? {
        terminals.first { tab in
            guard tab.profile.hasSameSSHConnection(as: profile) else { return false }
            if let target = tab.serverTarget { return target == row.id }
            return tab.id == row.deckID && tab.mayHaveTmuxSession
        }
    }

    func terminalDirectory() async throws -> ServerTerminals {
        let endpoint = profile
        let result = try await Commands.serverTerminals(endpoint)
        try Task.checkCancellation()
        guard endpoint.hasSameSSHConnection(as: profile) else { throw DeckError("SSH profile changed. Refresh the list.") }
        return result
    }
}

@MainActor extension WorkspaceModel {
    // Revalidate after the SSH round trip. Lookup and insertion have no
    // suspension point, so concurrent selections cannot create duplicate tabs.
    func joinTerminal(_ id: ServerTerminalID, in session: DesktopSession,
                      directory: ServerTerminals) throws -> TerminalTab {
        guard sessions.contains(where: { $0 === session }) else { throw DeckError("Profile removed") }
        guard let row = directory.sessions.first(where: { $0.id == id }) else {
            throw DeckError(directory.availabilityMessage(for: id))
        }
        let tab: TerminalTab
        if let local = session.localTerminal(for: row) {
            guard !local.isEnding else { throw DeckError("Terminal is closing") }
            tab = local
        } else {
            tab = makeTerminal(session)
            tab.rename(row.label)
            session.terminals.append(tab)
        }
        if !tab.desired {
            tab.bindExisting(id)
            tab.connect(verifiedTarget: row)
        }
        presentTerminal(tab, in: session, focusKeyboard: false)
        return tab
    }
}

struct ServerTerminalBrowser: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    @State private var directory: ServerTerminals?
    @State private var loading = true
    @State private var message = ""
    @State private var request = UUID()
    @State private var selection: ServerTerminalID?
    @State private var endpoint: Profile?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack").foregroundStyle(session.tint)
                Text("Server Terminals").font(.headline).fixedSize()
                Text(session.profile.name).foregroundStyle(session.tint).lineLimit(1)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh").disabled(loading)
                Button("Close") { model.terminalBrowser = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.orange).lineLimit(3).padding(10)
            }
            if let directory, !directory.sessions.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(directory.sessions) { row in
                            rowButton(row)
                            Divider()
                        }
                    }
                }.disabled(loading)
            } else if !loading && message.isEmpty {
                ContentUnavailableView(directory?.available == true ? "No tmux sessions" : "tmux unavailable",
                                       systemImage: "terminal", description: Text("Plain SSH shells cannot be reattached."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
        }
        .frame(width: 490, height: directory?.sessions.isEmpty == false ? 360 : 220, alignment: .top)
        .task(id: request) { await load() }
    }

    private func title(_ row: ServerTerminal, local: TerminalTab?) -> String {
        if let local, let index = session.terminals.firstIndex(where: { $0 === local }) {
            return local.label(number: index + 1)
        }
        return row.label
    }

    private func rowButton(_ row: ServerTerminal) -> some View {
        let local = session.localTerminal(for: row)
        return Button { refresh(row.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: local == nil ? "terminal" : "rectangle.on.rectangle")
                    .foregroundStyle(session.tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title(row, local: local)).fontWeight(.medium)
                        Text(row.command).foregroundStyle(.secondary)
                    }
                    Text([row.id.socket.rawValue, "$\(row.id.number)", row.directory].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength: 4)
                Label(String(row.clients), systemImage: "person.2").font(.caption).fixedSize().help("Attached clients")
                Text(local?.isOnline == true ? "Show" : "Join").foregroundStyle(session.tint).frame(width: 40).fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func refresh(_ target: ServerTerminalID? = nil) {
        selection = target
        loading = true
        request = UUID()
    }

    private func load() async {
        message = ""
        let previous = endpoint
        let target = selection
        do {
            let result = try await session.terminalDirectory()
            guard model.terminalBrowser === session else { return }
            directory = result
            endpoint = session.profile
            if let target, previous?.hasSameSSHConnection(as: session.profile) == true {
                _ = try model.joinTerminal(target, in: session, directory: result)
                model.terminalBrowser = nil
                return
            }
            if !result.unavailableSockets.isEmpty {
                message = "Cannot list tmux on " + result.unavailableSockets.joined(separator: ", ")
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
        loading = false
    }
}
