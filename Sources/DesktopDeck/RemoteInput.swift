import AppKit
import SwiftUI
import DeckCore
import CVNC

struct PendingPaste {
    let keys: [UInt32]
    let revision: Int
    let geometry: Int
    let action: Int
    let client: String?
}
struct FeedbackNotice: Identifiable {
    let id=UUID()
    let text: String
}
@MainActor extension DesktopSession {
    func showFeedback(_ text: String) {
        let notice=FeedbackNotice(text:text);feedback=notice
        Task {[weak self] in
            try? await Task.sleep(nanoseconds:1_800_000_000)
            if self?.feedback?.id==notice.id {self?.feedback=nil}
        }
    }
    func resetClipboard() {cancelImageTransfer();remoteClipboard=nil;clipboardInFlight=false;pendingPaste=nil;clipboardStatus="Idle";copyFeedbackIntent=CopyFeedbackIntent()}
    func receiveClipboard(_ text: String) {
        remoteClipboard=text
        if text.isEmpty,NSPasteboard.general.availableType(from:[.png,.tiff,.fileURL]) != nil {return}
        guard UserDefaults.standard.object(forKey:"syncFocusedClipboard") as? Bool ?? true,
              let inputView,inputView.session?.id==id,let window=inputView.window,window.isKeyWindow,NSApp.isActive,
              window.firstResponder === inputView else {return}
        copyRemoteClipboard(notify:copyFeedbackIntent.consume())
    }
    func copyRemoteClipboard(notify: Bool=true) {
        guard let text=remoteClipboard else {showFeedback("Remote clipboard is empty");return}
        if NSPasteboard.general.string(forType:.string) != text {
            NSPasteboard.general.clearContents();NSPasteboard.general.setString(text,forType:.string)
        }
        if notify {showFeedback("Copied")}
    }
    func sendClipboard(_ text: String,pasteKeys: [UInt32]?=nil) throws {
        guard active,let worker else {throw DeckError("Desktop is not connected")}
        guard text.utf8.count<=Int(DECK_CLIPBOARD_LIMIT) else {throw DeckError("Clipboard text exceeds 1 MB")}
        guard !clipboardInFlight else {throw DeckError("Clipboard transfer is still in progress")}
        cancelImageTransfer()
        guard worker.enqueue(.clipboard(text)) else { throw DeckError("INPUT_BACKPRESSURE: clipboard was not queued") }
        clipboardInFlight = true
        pendingPaste = pasteKeys.map { PendingPaste(keys: $0, revision: connectionRevision, geometry: geometry,
                                                     action: inputActionRevision, client: lease.owner) }
        clipboardStatus="Sending"
        clipboardFeedback=pasteKeys==nil ? "Clipboard sent":"Paste sent"
    }
    func clipboardSent(_ result: Int) {
        guard clipboardInFlight else {return}
        clipboardInFlight=false
        let paste=pendingPaste;pendingPaste=nil
        guard result>0 else {clipboardStatus=result == -1 ? "Server clipboard supports Latin-1 text only":"Clipboard transfer failed";showFeedback(clipboardStatus);return}
        clipboardStatus="Sent"
        if let paste {
            guard active, paste.revision == connectionRevision, paste.geometry == geometry,
                  paste.action == inputActionRevision, paste.client == lease.owner,
                  paste.client == nil ? hasKeyboardFocus : Date() < lease.expiry else {
                clipboardStatus = "Clipboard sent · paste cancelled"
                showFeedback(clipboardStatus)
                return
            }
            guard sendChord(paste.keys) else { clipboardStatus = "Paste not queued"; return }
        }
        showFeedback(clipboardFeedback)
    }
    var hasKeyboardFocus: Bool {
        guard let inputView, inputView.session === self, let window = inputView.window else { return false }
        return NSApp.isActive && window.isKeyWindow && window.firstResponder === inputView
    }
    func pasteMacClipboard(keys: [UInt32]?=[0xffe3,0x76], from board: NSPasteboard = .general) {
        // AppKit may consume the Command key-up even when reading the pasteboard fails.
        humanInput()
        releaseInput()
        if let inputView { inputView.window?.makeFirstResponder(inputView) }
        do {if let image=try ImageClipboard.read(board) {pasteImage(image,keys:keys);return}}
        catch {showFeedback(error.localizedDescription);return}
        guard let text=board.string(forType:.string) else {showFeedback("No text in Mac clipboard");return}
        do {try sendClipboard(text,pasteKeys:keys)} catch {showFeedback(error.localizedDescription)}
    }
    @discardableResult func sendChord(_ keys: [UInt32]) -> Bool {
        let alreadyDown = self.keys.pressed
        let events=keys.map{VNCWorker.Event.key($0,true)}+keys.reversed().filter { !alreadyDown.contains($0) }.map{VNCWorker.Event.key($0,false)}
        guard worker?.enqueueBatch(events)==true else {showFeedback("Input queue is full");return false};return true
    }
    func shortcut(_ keys: [UInt32]) {
        guard active else {showFeedback("Desktop is not connected");return}
        humanInput();releaseInput();inputView?.window?.makeFirstResponder(inputView)
        if sendChord(keys), keys.contains(0xffe3), keys.contains(0x63) { copyFeedbackIntent.request() }
    }
    func setModifier(_ key: UInt32, down: Bool) {
        guard active, let view = inputView, view.window?.makeFirstResponder(view) == true else { return }
        humanInput()
        if !changeKeys({ $0.hold(key, down: down) }) { showFeedback("Input queue is full") }
    }
}
struct FeedbackToast: View {
    @ObservedObject var session: DesktopSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {if let feedback=session.feedback {
            Text(feedback.text).font(.system(size:11,weight:.medium)).lineLimit(2)
                .padding(.horizontal,10).padding(.vertical,6)
                .background(DeckTheme.panel.opacity(0.96),in:Capsule())
                .overlay(Capsule().strokeBorder(session.tint.opacity(0.5),lineWidth:1))
                .shadow(color:.black.opacity(0.35),radius:6,y:2)
                .id(feedback.id).transition(.opacity.combined(with:.move(edge:.bottom)))
        }}.allowsHitTesting(false).animation(reduceMotion ? nil:.easeOut(duration:0.16),value:session.feedback?.id)
    }
}
