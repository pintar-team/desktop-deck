import AppKit
import SwiftUI

/// SwiftUI can refresh the toolbar for every video frame. AppKit owns one
/// immutable menu tree from mouse-down through the end of submenu tracking.
struct RemoteInputMenu: NSViewRepresentable {
    let session: DesktopSession
    let model: WorkspaceModel

    func makeNSView(context: Context) -> KeyboardMenuButton { KeyboardMenuButton() }
    func updateNSView(_ button: KeyboardMenuButton, context: Context) {
        button.bind(session, model: model)
    }
    static func dismantleNSView(_ button: KeyboardMenuButton, coordinator: ()) { button.cancel() }
}

@MainActor final class KeyboardMenuButton: NSButton {
    private weak var session: DesktopSession?
    private weak var model: WorkspaceModel?
    private var tracking: NSMenu?
    private var revision = -1
    private var geometry = -1
    private static let modifiers: [(String, UInt32)] = [
        ("Alt", 0xffe9), ("Ctrl", 0xffe3), ("Shift", 0xffe1), ("Super", 0xffeb)
    ]
    private var displayedHolds = Set<UInt32>()
    private var actions: [ObjectIdentifier: (DesktopSession) -> Void] = [:]
    override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 23) }
    override var acceptsFirstResponder: Bool { false }

    init() {
        super.init(frame: .zero)
        isBordered = false
        image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Keyboard and clipboard")
        imagePosition = .imageOnly
        toolTip = "Keyboard and clipboard"
        setAccessibilityLabel("Keyboard and clipboard")
        target = self
        action = #selector(openMenu)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func bind(_ session: DesktopSession, model: WorkspaceModel) {
        if self.session !== session || !session.active || revision != session.connectionRevision || geometry != session.geometry {
            cancel()
        } else if tracking != nil { return }
        self.model = model
        self.session = session
        isEnabled = session.active
        if displayedHolds != session.keys.held {
            displayedHolds = session.keys.held
            let names = Self.modifiers.filter { displayedHolds.contains($0.1) }.map { $0.0 }
            let label = names.isEmpty ? "Keyboard and clipboard" : "Held · " + names.joined(separator: " + ")
            image = NSImage(systemSymbolName: names.isEmpty ? "keyboard" : "keyboard.fill", accessibilityDescription: label)
            toolTip = label
            setAccessibilityLabel(label)
        }
        contentTintColor = NSColor(session.tint).withAlphaComponent(session.keys.held.isEmpty ? 0.8 : 1)
    }
    func cancel() {
        actions.removeAll()
        tracking?.cancelTracking()
    }

    private func add(_ menu: NSMenu, _ title: String, checked: Bool? = nil, enabled: Bool = true,
                     _ action: @escaping (DesktopSession) -> Void) {
        let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        if let checked { item.state = checked ? .on : .off }
        actions[ObjectIdentifier(item)] = action
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let session, session.active, model?.focused === session,
              session.connectionRevision == revision, session.geometry == geometry,
              session.inputView?.window === window, window?.isKeyWindow == true,
              let action = actions[ObjectIdentifier(item)] else { return }
        action(session)
    }

    @objc private func openMenu() {
        guard let session, let model, session.active, tracking == nil else { return }
        revision = session.connectionRevision
        geometry = session.geometry
        let menu = NSMenu()
        menu.autoenablesItems = false
        add(menu, "Paste Mac clipboard · ⌘V") { $0.pasteMacClipboard() }
        add(menu, "Paste into terminal · Ctrl+Shift+V") { $0.pasteMacClipboard(keys: [0xffe3, 0xffe1, 0x76]) }
        add(menu, "Send Mac clipboard without pasting") { $0.pasteMacClipboard(keys: nil) }
        if session.imageUploading { add(menu, "Cancel image transfer") { $0.cancelImageTransfer() } }
        add(menu, "Copy remote clipboard to Mac", enabled: session.remoteClipboard != nil) { $0.copyRemoteClipboard() }
        let sync = UserDefaults.standard.object(forKey: "syncFocusedClipboard") as? Bool ?? true
        add(menu, "Receive clipboard from focused desktop", checked: sync) { _ in
            UserDefaults.standard.set(!sync, forKey: "syncFocusedClipboard")
        }
        menu.addItem(.separator())
        add(menu, "Copy · Ctrl+C") { $0.shortcut([0xffe3, 0x63]) }
        add(menu, "Alt+Tab") { $0.shortcut([0xffe9, 0xff09]) }
        add(menu, "Ctrl+Alt+Delete") { $0.shortcut([0xffe3, 0xffe9, 0xffff]) }
        add(menu, "Escape") { $0.shortcut([0xff1b]) }
        add(menu, "Super / Windows") { $0.shortcut([0xffeb]) }
        let modifiers = NSMenu(title: "Hold modifier")
        modifiers.autoenablesItems = false
        menu.addItem(withTitle: modifiers.title, action: nil, keyEquivalent: "").submenu = modifiers
        for (name, key) in Self.modifiers {
            let held = session.keys.held.contains(key)
            add(modifiers, name, checked: held) { $0.setModifier(key, down: !held) }
        }
        modifiers.addItem(.separator())
        add(modifiers, "Release all keys") { $0.humanInput(); $0.releaseInput() }
        tracking = menu
        model.keyboardMenuTracking = true
        defer {
            tracking = nil
            actions.removeAll()
            model.keyboardMenuTracking = false
            if self.session === session { bind(session, model: model) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }
}
