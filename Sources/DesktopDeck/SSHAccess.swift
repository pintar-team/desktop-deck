import AppKit
import DeckCore
import SwiftUI

@MainActor extension WorkspaceModel {
    func inspectKey(_ session: DesktopSession) {
        let profile = session.profile
        keyInspection?.cancel()
        keyInspection = Task { [weak self, weak session] in
            guard let report = try? await SSHFailure.diagnose(.inspection, profile: profile),
                  !Task.isCancelled, let self, let session, self.sshRequest == nil,
                  self.sessions.contains(where: { $0 === session }),
                  profile.hasSameSSHConnection(as: session.profile) else { return }
            self.sshRequest = SSHRequest(profile: profile, issue: report.issue,
                                         keys: report.request?.keys ?? [], manual: true)
        }
    }

    func finishUnlock(_ source: SSHRequest, key: URL) {
        guard sshRequest?.id == source.id else { return }
        sshRequest = nil
        if source.manual, !source.keys.contains(key),
           sessions.contains(where: { $0.id == source.profile.id && $0.profile.hasSameSSHConnection(as: source.profile) }) {
            SSHIdentity.shared.choose(key, for: source.profile)
        }
        func shouldRetry(_ pending: SSHRequest?, profile: Profile) -> Bool {
            guard let pending, pending.profile.hasSameSSHConnection(as: profile),
                  pending.matches(source, key: key) else { return false }
            if !pending.keys.contains(key) { SSHIdentity.shared.choose(key, for: profile) }
            return true
        }
        for session in sessions {
            if session.desired && session.needsAction && shouldRetry(session.sshRequest, profile: session.profile) {
                connect(session)
            }
            for tab in session.terminals where !tab.isEnding && shouldRetry(tab.sshRequest, profile: tab.profile) {
                tab.connect()
            }
        }
    }
}

struct SSHUnlockButton: View {
    @ObservedObject var model: WorkspaceModel
    let request: SSHRequest
    var body: some View {
        Button { model.keyInspection?.cancel(); model.sshRequest = request } label: { Label("Unlock SSH Key…", systemImage: "key") }
            .help(request.issue.localizedDescription)
    }
}

struct SSHUnlockSheet: View {
    @ObservedObject var model: WorkspaceModel
    let request: SSHRequest
    @State private var key: URL?
    @State private var passphrase = ""
    @State private var remember = false
    @State private var problem: String?
    @State private var job: Task<Void, Never>?
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.manual ? "SSH Key" : "Unlock SSH Key", systemImage: "key.fill").font(.headline)
            Text(request.profile.name).fontWeight(.medium).lineLimit(1)
            Text(request.issue.localizedDescription).font(.callout).foregroundStyle(.secondary)
            if request.issue.canUnlock { keyFields }
            if let problem { Text(problem).foregroundStyle(.orange).font(.callout) }
            HStack {
                if job != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(request.issue.canUnlock ? "Cancel" : "Close") { job?.cancel(); model.sshRequest = nil }.keyboardShortcut(.cancelAction)
                if request.issue.canUnlock {
                    Button(request.manual ? "Load Key" : "Unlock & Retry", action: submit)
                        .keyboardShortcut(.defaultAction).disabled(key == nil || job != nil)
                }
            }
        }
        .padding(22).frame(width: 410).interactiveDismissDisabled(job != nil)
        .onAppear { key = request.keys.first; focused = true }
        .onDisappear { job?.cancel(); passphrase = "" }
    }
    private var keyFields: some View {
        Group {
            HStack {
                Menu {
                    ForEach(request.keys, id: \.self) { url in
                        Button(url.path) { select(url) }
                    }
                    Divider()
                    Button("Choose Key…", action: browse)
                } label: { Text(key?.lastPathComponent ?? "Choose a private key…").lineLimit(1) }
                .help(key?.path ?? "Choose a local SSH private key")
                Button("Browse…", action: browse)
            }
            SecureField("Key passphrase", text: $passphrase).focused($focused)
            Toggle("Remember in Keychain", isOn: $remember)
        }.disabled(job != nil)
    }
    private func select(_ url: URL) {
        key = url.standardizedFileURL
        passphrase = ""
        problem = nil
        focused = true
    }
    private func browse() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Choose Key"
        if panel.runModal() == .OK, let url = panel.url { select(url) }
    }
    private func submit() {
        guard let key, job == nil else { return }
        problem = nil
        job = Task { [secret = passphrase] in
            defer { job = nil }
            do {
                try await Commands.unlock(key, passphrase: secret, remember: remember)
                try Task.checkCancellation()
                model.finishUnlock(request, key: key)
            } catch {
                problem = error.localizedDescription
                focused = true
            }
        }
        passphrase = ""
    }
}
