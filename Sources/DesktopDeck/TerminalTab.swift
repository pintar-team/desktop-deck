import AppKit
import SwiftUI
import SwiftTerm
import DeckCore

final class TerminalTiming: @unchecked Sendable {
    private let lock=NSLock()
    private var inputAt: TimeInterval?
    private var outputBatches=0
    var revision: Int {lock.lock();defer{lock.unlock()};return outputBatches}
    private var eventDelay: Double?,echoDelay: Double?
    func input(eventTime: TimeInterval?=nil) {
        let now=ProcessInfo.processInfo.systemUptime
        lock.lock();defer{lock.unlock()}
        inputAt=now
        if let eventTime {eventDelay=max(0,(now-eventTime)*1000)}
    }
    func output() {
        let now=ProcessInfo.processInfo.systemUptime
        lock.lock();defer{lock.unlock()}
        if let inputAt,now-inputAt<2 {echoDelay=(now-inputAt)*1000}
        outputBatches += 1
        inputAt=nil
    }
    func reset() {lock.lock();inputAt=nil;eventDelay=nil;echoDelay=nil;lock.unlock()}
    var snapshot: [String:Double] {
        lock.lock();defer{lock.unlock()}
        return ["eventDispatchMs":eventDelay,"inputToNextOutputMs":echoDelay].compactMapValues{$0}
    }
}

@MainActor final class DeckTerminalView: LocalProcessTerminalView {
    var human: (()->Void)?
    var feedback: ((String)->Void)?
    var timing = TerminalTiming()
    private var retired = false
    private var reportedViewportPixels = false
    private var monitor: Any?
    static let background = NSColor(srgbRed: 0.035, green: 0.046, blue: 0.065, alpha: 1)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard !retired else { return }
        guard window != nil else {
            if isUsingMetalRenderer { try? setUseMetal(false) }
            return
        }
        // Full-frame TUI updates must not depend on reusing individual row buffers.
        metalBufferingMode = .perFrameAggregated
        try? setUseMetal(true) // SwiftTerm retains Core Graphics if Metal is unavailable.
        refreshDisplay()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window === window, ownsKeyboardFocus {
                human?()
                if event.type == .keyDown { timing.input(eventTime: event.timestamp) }
            }
            return event
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        if oldSize != newSize { reportedViewportPixels = false }
    }

    // In tmux's "latest" mode, a resize makes this client current. Alternate
    // between viewport and cell-grid pixel bounds so the PTY reports a change
    // even when its rows and columns are unchanged. Never send input to a shell.
    func fitSharedTerminal() {
        guard let tab = processDelegate as? TerminalTab, tab.view === self,
              tab.persistent, tab.isOnline, !retired, window?.isKeyWindow == true,
              !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return }
        var size = getWindowSize()
        guard size.ws_col > 1, size.ws_row > 1 else { return }
        if !reportedViewportPixels {
            let pixels = convertToBacking(bounds).size
            let width = UInt16(clamping: Int(pixels.width))
            let height = UInt16(clamping: Int(pixels.height))
            if width == size.ws_xpixel && height == size.ws_ypixel {
                // Pixel dimensions are optional for a character terminal.
                size.ws_xpixel = 0
                size.ws_ypixel = 0
            } else {
                size.ws_xpixel = width
                size.ws_ypixel = height
            }
        }
        if process.updateWindowSize(&size) { reportedViewportPixels.toggle() }
    }

    func retire() {
        guard !retired else { return }
        retired = true
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        processDelegate = nil
        setProcessOutputHandler(nil)
        // SwiftTerm requires the owner to keep the surface alive until all
        // submitted GPU commands have completed. Temporary detaches skip this.
        if !updateUiClosed() {
            Task { @MainActor in
                repeat {
                    try? await Task.sleep(for: .milliseconds(50))
                } while !self.updateUiClosed()
            }
        }
    }

    func refreshDisplay() {
        requestRedraw()
        needsDisplay = true
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    override func mouseDown(with event: NSEvent) {
        human?()
        if !event.modifierFlags.contains(.shift) { fitSharedTerminal() }
        super.mouseDown(with: event)
    }
    override func paste(_ sender: Any) {
        human?();timing.input();super.paste(sender)
        if NSPasteboard.general.string(forType:.string) != nil {feedback?("Pasted")}
    }
    override func copy(_ sender: Any) {
        human?();let change=NSPasteboard.general.changeCount;super.copy(sender)
        if NSPasteboard.general.changeCount != change {feedback?("Copied")}
    }
}
@MainActor final class TerminalTab: ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    let id: UUID
    let profile: Profile
    @Published private var remoteTitle = ""
    @Published private(set) var customTitle: String?
    var title: String { customTitle ?? (remoteTitle.isEmpty ? "Terminal" : remoteTitle) }
    func label(number: Int) -> String {
        customTitle == nil && title == "Terminal" ? "Terminal \(number)" : title
    }
    func rename(_ name: String) {
        let clean = Self.cleanTitle(name)
        customTitle = clean.isEmpty ? nil : clean
    }
    private static func cleanTitle(_ name: String) -> String {
        let printable = name.prefix(160).unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }
        return String(String(printable).trimmingCharacters(in: .whitespaces).prefix(64))
    }
    struct Connection: Equatable {
        let indicator: ConnectionIndicator, message: String
    }
    @Published private(set) var connection=Connection(indicator:.offline,message:"Disconnected")
    var status: String {connection.message}
    var isOnline: Bool {connection.indicator == .online}
    private func report(_ indicator: ConnectionIndicator,_ message: String) {connection=Connection(indicator:indicator,message:message)}
    private func reportFailure(_ message: String) {desired=false;report(.attention,message)}
    @Published private(set) var sshRequest: SSHRequest?
    @Published var persistent=false
    @Published private(set) var isEnding=false
    private(set) var tmuxSessionPossible: Bool?
    // A joined session is never owned by this local tab, even after relaunch.
    private(set) var serverTarget: ServerTerminalID?
    func bindExisting(_ target: ServerTerminalID) {
        serverTarget = target
        tmuxSessionPossible = true
    }
    var mayHaveTmuxSession: Bool {serverTarget != nil || profile.terminalMode != "plain" && tmuxSessionPossible != false}
    @Published var generation=0
    var outputRevision: Int {view.timing.revision}
    @Published private(set) var view=DeckTerminalView(frame:NSRect(x:0,y:0,width:800,height:260))
    var lease=InputLease()
    var desired=false
    private var reconnect: Task<Void,Never>?
    private var processActive=false
    private var stopping=false
    private var retry=0
    private var startedAt: ContinuousClock.Instant?
    private let reader = TerminalReader()
    private var commands: TerminalCommands { TerminalCommands(id: id) }

    init(profile: Profile,id: UUID=UUID(),tmuxSessionPossible: Bool?=nil) {
        self.profile=profile; self.id=id; self.tmuxSessionPossible=tmuxSessionPossible
        configure(view)
    }
    private func configure(_ view: DeckTerminalView) {
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.nativeBackgroundColor = DeckTerminalView.background
        view.nativeForegroundColor = NSColor(srgbRed: 0.87, green: 0.9, blue: 0.94, alpha: 1)
        view.minimumContrastRatio = 4.5
        let palette = [
            0x151b26, 0xff727d, 0x76da9c, 0xf0c675, 0x7ca9ff, 0xc499ff, 0x53d5d0, 0xdde5ef,
            0x7d8ca1, 0xff9a9e, 0x9fe5af, 0xffda92, 0x9fc3ff, 0xd7baff, 0x8be8e2, 0xf5f8ff
        ]
        view.installColors(palette.map { rgb in
            SwiftTerm.Color(red8: UInt16(rgb >> 16), green8: UInt16((rgb >> 8) & 255), blue8: UInt16(rgb & 255))
        })
        view.human = { [weak self] in self?.lease.human() }
        let timing = view.timing
        view.setProcessOutputHandler { timing.output() }
    }

    // Only after the old SSH process exits. tmux will repaint into a clean
    // parser, even if the previous PTY died midway through an escape sequence.
    private func replaceEmulator() {
        let previous = view
        let next = DeckTerminalView(frame: previous.frame)
        next.feedback = previous.feedback
        next.timing = previous.timing
        configure(next)
        remoteTitle = ""
        view = next
        previous.retire()
    }
    func connect(verifiedTarget: ServerTerminal? = nil) {
        guard !isEnding else {return}
        lease = InputLease()
        retry = 0
        startConnectionAttempt(verifiedTarget: verifiedTarget)
    }
    private func startConnectionAttempt(verifiedTarget: ServerTerminal? = nil) {
        guard profile.usesSSH else { reportFailure("SSH is not configured for this profile"); return }
        sshRequest=nil
        desired=true; reconnect?.cancel(); generation += 1
        let g=generation; report(.connecting,"Connecting")
        if processActive {
            stopping=true;view.terminate()
            reconnect=Task { [weak self] in
                try? await Task.sleep(nanoseconds:5_000_000_000)
                guard let self,!Task.isCancelled,desired,processActive else {return}
                reportFailure("SSH is still closing · retry")
            }
            return
        }
        reconnect=Task { [weak self] in
            guard let self else { return }
            do {
                var tmuxCommand: String?
                var sharedSize: SharedTerminalSize?
                if let verifiedTarget, verifiedTarget.id == serverTarget {
                    tmuxCommand = verifiedTarget.id.attach
                    sharedSize = verifiedTarget.sharedSize
                } else if let target = serverTarget {
                    let directory = try await Commands.serverTerminals(profile)
                    guard !Task.isCancelled, desired, generation == g else { return }
                    guard let row = directory.sessions.first(where: { $0.id == target }) else {
                        reportFailure(directory.availabilityMessage(for: target))
                        return
                    }
                    tmuxCommand = row.id.attach
                    sharedSize = row.sharedSize
                } else if profile.terminalMode != "plain" {
                    let output = try await Commands.ssh(profile, commands.probe)
                    if output.contains("DECK_TMUX") { tmuxCommand = commands.attach(after: output) }
                    sharedSize = commands.sharedSize(in: output)
                }
                guard !Task.isCancelled,desired,generation==g else { return }
                let useTmux = tmuxCommand != nil
                tmuxSessionPossible = tmuxSessionPossible == true || useTmux
                if persistent || view.terminalInputStateSnapshot()?.isAlternateBuffer == true {
                    replaceEmulator()
                }
                // A background restoration has no mounted view yet. Its placeholder
                // frame must never shrink a session currently used by another Mac.
                if useTmux, let sharedSize, view.window == nil {
                    view.resize(cols: sharedSize.columns, rows: sharedSize.rows)
                    view.setFrameSize(view.getOptimalFrameSize().size)
                }
                persistent=useTmux;processActive=true;startedAt=ContinuousClock.now;view.timing.reset()
                view.startProcess(
                    executable: "/usr/bin/ssh",
                    args: Commands.arguments(profile, interactive: true) + ["--", profile.sshHost, tmuxCommand ?? TerminalCommands.plain],
                    environment: Shell.sshTerminalEnvironment()
                )
                report(.online,persistent ? "Connected · persistent" : "Connected · plain SSH")
            } catch {
                await handleFailure(error, revision: g)
            }
        }
    }
    private func handleFailure(_ error: Error, revision: Int) async {
        guard !Task.isCancelled, generation == revision, desired else { return }
        let message = error.localizedDescription
        if let issue = error as? SSHIssue, !issue.transient {
            guard let failure = try? await SSHFailure.diagnose(issue, profile: profile),
                  !Task.isCancelled, generation == revision, desired else { return }
            sshRequest = failure.request
            reportFailure(failure.localizedDescription)
        } else if (error as? SSHIssue)?.transient ?? Shell.isTransientSSHFailure(message) {
            scheduleReconnect(after: message)
        } else { reportFailure(message) }
    }
    // A PTY combines server output with local diagnostics. Never infer a passphrase
    // request from terminal text. Only probe a plain shell after an early SSH failure.
    private func checkEarlyExit() {
        let revision = generation
        report(.connecting, "Checking SSH connection")
        reconnect = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await Commands.ssh(profile, "true")
                guard !Task.isCancelled, generation == revision, desired else { return }
                reportFailure("SSH shell exited. Reconnect to open a new shell.")
            } catch {
                await handleFailure(error, revision: revision)
            }
        }
    }
    private func scheduleReconnect(after message: String) {
        guard retry + 1 < ConnectionLimits.attempts else {
            reportFailure("Reconnect attempts exhausted · \(message)")
            return
        }
        let delay = RetryPolicy.delay(attempt: retry, jitter: 1)
        retry += 1
        report(.connecting, "Reconnecting · \(retry + 1)/\(ConnectionLimits.attempts) · \(message)")
        let revision = generation
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, desired, generation == revision else { return }
            startConnectionAttempt()
        }
    }
    func detach() {
        guard !isEnding else {return}
        sshRequest=nil
        desired=false; generation += 1; reconnect?.cancel(); stopping=processActive; view.terminate(); report(.offline,"Detached"); lease=InputLease()
    }
    func end() async throws {
        guard serverTarget == nil else { throw DeckError("Use Close Tab Only for a joined server terminal.") }
        guard !isEnding else {throw DeckError("Terminal is already closing")}
        detach()
        isEnding=true
        report(.connecting,"Ending terminal…")
        defer {isEnding=false}
        do {
            // Wait for the attaching SSH client before touching its tmux session.
            let deadline=ContinuousClock.now.advanced(by:.seconds(5))
            while processActive {
                guard ContinuousClock.now < deadline else {throw DeckError("SSH is still closing · retry")}
                try await Task.sleep(for:.milliseconds(50))
            }
            if mayHaveTmuxSession {
                do {
                    _ = try await Commands.ssh(profile, commands.end)
                } catch let error as DeckError where commands.isAlreadyEnded(error.localizedDescription) {
                    // The shell or tmux server exited before the tab was closed.
                }
                tmuxSessionPossible=false
            }
            report(.offline,"Ended")
        } catch {
            reportFailure(error.localizedDescription)
            throw error
        }
    }
    func send(_ text: String) { view.timing.input();view.send(source:view,data:Array(text.utf8)[...]) }
    func read(limit: Int) async throws -> TerminalRead {
        // A reconnect may change both the generation and the emulator while
        // a snapshot is being copied. Retry reads only, never terminal input.
        for _ in 0..<3 {
            try Task.checkCancellation()
            let source = view, revision = generation
            let result = await reader.read(source, generation: revision, cursor: outputRevision, limit: limit)
            if view === source, generation == revision { return result }
        }
        throw DeckError("Terminal session changed. Read again.")
    }
    func sizeChanged(source: LocalProcessTerminalView,newCols: Int,newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard source === view else { return }
        let clean = Self.cleanTitle(title)
        if remoteTitle != clean { remoteTitle = clean }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView,directory: String?) {}
    func processTerminated(source: TerminalView,exitCode: Int32?) {
        guard source === view else { return }
        processActive=false
        let uptime = startedAt.map { $0.duration(to: .now) }
        startedAt = nil
        if stopping {
            stopping=false;reconnect?.cancel()
            if desired {startConnectionAttempt()}
            return
        }
        lease=InputLease(); generation += 1
        guard desired else { return }
        if persistent {
            if let uptime, uptime >= .seconds(ConnectionLimits.stableSeconds) { retry = 0 }
            scheduleReconnect(after: "SSH connection ended")
        } else if exitCode == 255, let uptime, uptime < .seconds(10) {
            checkEarlyExit()
        } else {
            desired=false
            report(exitCode==0 ? .offline:.attention, "Disconnected · reconnect opens a new shell")
        }
    }
    func processFailedToStart(source: TerminalView,error: LocalProcessError) {
        guard source === view else { return }
        processActive=false;stopping=false;startedAt=nil;reportFailure("SSH process could not start")
    }
}
@MainActor final class TerminalContainer: NSView {
    private(set) var terminal: DeckTerminalView?
    var focusRequest: KeyboardFocusRequest?
    init(_ terminal: DeckTerminalView) {
        super.init(frame:.zero)
        wantsLayer=true;layer?.masksToBounds=true
        bind(terminal)
    }
    required init?(coder: NSCoder) {fatalError("init(coder:) unavailable")}
    func bind(_ next: DeckTerminalView) {
        guard terminal !== next else {fitTerminal();return}
        let restoreFocus=ownsFirstResponder
        unbind();terminal=next;addSubview(next);fitTerminal()
        if restoreFocus {window?.makeFirstResponder(next)}
    }
    private var ownsFirstResponder: Bool {
        terminal?.superview===self && terminal?.ownsKeyboardFocus==true
    }
    func unbind() {
        if let terminal,terminal.superview===self {
            if ownsFirstResponder {window?.makeFirstResponder(nil)}
            terminal.removeFromSuperview()
        }
        terminal=nil;focusRequest=nil
    }
    private func fitTerminal() {
        guard let terminal,terminal.superview===self else {return}
        terminal.setFrameOrigin(.zero)
        // SwiftTerm resizes its terminal model and PTY in setFrameSize.
        // Assigning the frame rectangle can bypass that AppKit override.
        // SwiftUI can briefly propose a near-zero size during a view switch.
        // Do not resize the remote PTY down to one row and reflow its history.
        guard bounds.width >= 80, bounds.height >= 32 else { return }
        if terminal.frame.size != bounds.size { terminal.setFrameSize(bounds.size) }
        focusRequest?.schedule(on:terminal)
    }
    override func setFrameSize(_ size: NSSize) {super.setFrameSize(size);fitTerminal()}
    override func layout() {super.layout();fitTerminal()}
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();fitTerminal()}
}
struct TerminalSurface: NSViewRepresentable {
    @ObservedObject var tab: TerminalTab
    var focusRequest: KeyboardFocusRequest?=nil
    func makeNSView(context: Context) -> TerminalContainer {TerminalContainer(tab.view)}
    func updateNSView(_ nsView: TerminalContainer,context: Context) {nsView.bind(tab.view);nsView.focusRequest=focusRequest;focusRequest?.schedule(on:tab.view)}
    static func dismantleNSView(_ nsView: TerminalContainer,coordinator: ()) {nsView.unbind()}
    func sizeThatFits(_ proposal: ProposedViewSize,nsView: TerminalContainer,context: Context) -> CGSize? {
        CGSize(width:proposal.width ?? 800,height:proposal.height ?? 400)
    }
}
