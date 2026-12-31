import SwiftUI
import AppKit
import DeckCore

@main struct DesktopDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var model=WorkspaceModel()
    var body: some Scene {
        WindowGroup("Desktop Deck",id:"main") {
            WorkspaceView(model:model).frame(minWidth:860,minHeight:580)
                .preferredColorScheme(.dark).tint(DeckTheme.accent)
                .font(.system(.body,design:.rounded))
                .onAppear { delegate.model=model; model.start() }
        }.defaultSize(width:1440,height:900).windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .commands {
            CommandGroup(replacing:.newItem) {}
            CommandGroup(after:.newItem) {
                Button("Import configuration…"){model.importConfigurationFile()}
                Button("Export configuration…"){model.exportConfiguration()}
            }
            CommandMenu("Terminal") {
                Button("Server Terminals…") { model.terminalBrowser = model.focused }
                    .disabled(model.focused?.profile.usesSSH != true)
                Divider()
                Button("Connection Terminals") { model.toggleTerminalGrid() }
                    .keyboardShortcut("g", modifiers: [.option, .command])
                    .disabled(model.focused?.profile.usesSSH != true)
                Button("All Terminals") { model.showTerminalGrid() }
                    .keyboardShortcut("g", modifiers: [.option, .command, .shift])
                if model.viewMode.showsTerminal, let session = model.focused {
                    Button("New Terminal") { _ = model.openTerminal(session) }
                        .keyboardShortcut("t", modifiers: .command)
                    Divider()
                    Button("Previous Terminal") { model.cycleTerminal(by: -1) }
                        .keyboardShortcut("[", modifiers: [.command, .shift])
                        .disabled(session.terminals.count < 2)
                    Button("Next Terminal") { model.cycleTerminal(by: 1) }
                        .keyboardShortcut("]", modifiers: [.command, .shift])
                        .disabled(session.terminals.count < 2)
                } else {
                    Button("Show Terminal") { model.setViewMode(.terminal, focusKeyboard: true) }
                        .disabled(model.focused?.profile.usesSSH != true)
                }
            }
            CommandMenu("Connection") {
                Button("Connect all in workspace") { model.visible.forEach(model.connectIfNeeded) }
                Button("Disconnect workspace") { model.visible.forEach{model.disconnect($0)} }
                Button("Full screen"){model.toggleFullScreen()}.keyboardShortcut("f",modifiers:[.control,.command])
                Divider()
                Button("Previous Connection") { model.cycleConnection(by: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                Button("Next Connection") { model.cycleConnection(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                Button("Overview / Focus") {model.setViewMode(model.viewMode == .overview ? model.focused?.profile.preferredSurface ?? .desktop:.overview,focusKeyboard:true)}.keyboardShortcut("g",modifiers:[.command,.shift])
                Button("Desktop / Terminal") {
                    model.setViewMode(model.viewMode == .terminal ? .desktop:.terminal,focusKeyboard:true)
                }.keyboardShortcut("t",modifiers:[.command,.shift])
                Button("Auto-hide / Show interface") {
                    let mode=UserDefaults.standard.string(forKey:"chromeMode") ?? "normal"
                    UserDefaults.standard.set(mode=="normal" ? "auto":"normal",forKey:"chromeMode")
                }.keyboardShortcut("i",modifiers:[.command,.shift])
            }
        }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: WorkspaceModel?
    private var termination: DispatchSourceSignal?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model?.stop()
        VNCWorker.finishShutdown()
    }
    func applicationDidResignActive(_ notification: Notification) { model?.sessions.forEach{$0.releaseInput()};model?.updateRenderingRates() }
    @objc private func windowGainedFocus(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        (window.firstResponder as? DeckTerminalView)?.fitSharedTerminal()
    }
    @objc private func windowLostFocus(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        for session in model?.sessions ?? [] where session.inputView?.window === window {
            session.releaseInput()
        }
    }
    @objc private func menuTrackingBegan(_ notification: Notification) {
        for session in model?.sessions ?? [] where session.inputView?.window?.isKeyWindow == true {
            session.releaseInput(physicalOnly: true)
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowGainedFocus), name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowLostFocus), name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuTrackingBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        if let icon=Bundle.main.url(forResource:"AppIcon",withExtension:"icns") {NSApplication.shared.applicationIconImage=NSImage(contentsOf:icon)}
        for (name,enabled) in [(NSWindow.didEnterFullScreenNotification,true),(NSWindow.didExitFullScreenNotification,false)] {
            NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) {[weak self] _ in Task {@MainActor in self?.model?.isFullScreen=enabled}}
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didHideNotification,
                     NSApplication.didUnhideNotification] {
            NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in self?.model?.updateRenderingRates() }
            }
        }
        signal(SIGTERM,SIG_IGN)
        termination=DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main)
        termination?.setEventHandler { NSApplication.shared.terminate(nil) }; termination?.resume()
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in guard let model=self?.model else { return }; model.sessions.filter{$0.desired && !$0.active && !$0.needsAction}.forEach{model.connect($0)} }
        }
    }
}
