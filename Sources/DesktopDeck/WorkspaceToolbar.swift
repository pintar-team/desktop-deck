import AppKit
import SwiftUI
import DeckCore

struct ModeButtons: View {
    let mode: ViewMode
    let supportsSSH: Bool
    let supportsVNC: Bool
    let tint: Color
    let select: (ViewMode)->Void
    var body: some View {
        HStack(spacing:0){ForEach(ViewMode.allCases){item in
            Button {select(item)} label:{
                Image(systemName:item.symbol).font(.system(size:12,weight:.medium)).frame(width:27,height:23)
                    .foregroundStyle(tint.opacity(mode==item ? 1:0.45))
                    .background(mode==item ? tint.opacity(0.16):.clear,in:RoundedRectangle(cornerRadius:3))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled((item.showsTerminal && !supportsSSH) || (item.showsDesktop && !supportsVNC)).help(item.title)
                .accessibilityLabel(item.title).accessibilityValue(mode==item ? "Selected":"")
        }}.fixedSize()
    }
}
/// Only unused toolbar space opts into dragging the local window.
struct ToolbarDragSpace: View {
    var body: some View {
        Spacer(minLength: 24)
            .frame(height: 28)
            .overlay(DragHandle())
    }

    private struct DragHandle: NSViewRepresentable {
        func makeNSView(context: Context) -> HandleView { HandleView() }
        func updateNSView(_ view: HandleView, context: Context) {}
    }

    final class HandleView: NSView {
        private var anchor: NSPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            anchor = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let anchor, let window, !window.styleMask.contains(.fullScreen) else { return }
            // Only a press that started on this handle may move the window.
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? window.screen
            var frame = window.frame
            frame.origin = NSPoint(x: point.x - anchor.x, y: point.y - anchor.y)
            window.setFrameOrigin(window.constrainFrameRect(frame, to: screen).origin)
        }

        override func mouseUp(with event: NSEvent) { anchor = nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            anchor = nil
        }
    }
}

struct FocusedConnectionControls: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var body: some View {
      HStack(spacing:5) {
        Text(session.profile.name).font(.system(size:11,weight:.semibold)).foregroundStyle(session.tint).lineLimit(1).frame(maxWidth:150,alignment:.leading).fixedSize(horizontal:true,vertical:false).help(session.profile.name)
        if session.profile.sessionManager {sessionMenu.fixedSize()}
        ToolbarDragSpace()
        HStack(spacing:5) {
            if model.viewMode.showsDesktop {
                RemoteInputMenu(session:session, model:model).fixedSize()
                Menu {
                    Button("Fit entire desktop"){session.zoom=1;session.pan = .zero}
                    Button("100% pixels") {if let view=session.inputView,session.frame != nil,let window=view.window,
                        let zoom=view.transform.pixelZoom(backingScale:window.backingScaleFactor) {session.zoom=zoom;session.pan = .zero}}
                    ForEach([1.5,2,3,4],id:\.self){z in Button("\(Int(z*100))% of fit"){session.zoom=z}}
                } label:{Image(systemName:"plus.magnifyingglass")}.help("Zoom").fixedSize()
                Picker("Quality",selection:$session.profile.quality){Text("Auto").tag("auto");Text("Text").tag("text");Text("Balanced").tag("balanced");Text("Economy").tag("economy")}
                    .labelsHidden().fixedSize().onChange(of:session.profile.quality){_,_ in session.quality();model.persist()}
                ResolutionControl(session:session).fixedSize()
            }
            Menu {ConnectionActions(session:session,model:model)} label:{
                Image(systemName:session.isOnline ? "link":"arrow.clockwise").foregroundStyle(session.isOnline ? session.tint:.orange)
            }.help(session.tooltip).fixedSize()
        }.fixedSize()
      }
    }
    private var sessionMenu: some View {
        Menu(session.profile.display.isEmpty ? "Screen":"Screen \(session.profile.display)") {
            if let previous=session.previousDisplay {Button("Previous desktop \(previous)"){model.selectSession(session,display:previous)};Divider()}
            ForEach(session.remoteSessions,id:\.display){remote in
                Button(remote.display){model.selectSession(session,display:remote.display)}
            }
            Divider();Button("Refresh sessions"){Task{await model.refreshSessions(session)}}
            Button("Create new desktop"){Task{do{try await model.createSession(session)}catch{session.detail=error.localizedDescription}}}
        }.task(id:session.id){await model.refreshSessions(session)}
    }
}
struct ConnectionActions: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        if session.profile.usesSSH {
            Button("Server Terminals…") { model.terminalBrowser = session }
        }
        if let request = session.pendingKey { SSHUnlockButton(model: model, request: request) }
        else if session.profile.usesSSH { Button("Check SSH Key…") { model.inspectKey(session) } }
        Button(session.wantsConnection || session.isOnline ? "Reconnect now":"Connect"){model.connect(session)}
        if session.wantsConnection || session.isOnline {Button("Disconnect"){model.disconnect(session)}}
        if session.attemptNumber>0 {Divider();Text("Attempt \(session.attemptNumber) of \(ConnectionLimits.attempts)")}
        if !session.lastError.isEmpty {Text(session.lastError)}
    }
}
struct ConnectionOrderMenu: View {
    let session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var sidebar=false
    var body: some View {
        let order=sidebar ? model.sidebarSessions.map(\.id):model.workspace.profiles
        let index=order.firstIndex(of:session.id)
        Menu("Order") {
            Button("Move earlier"){move(by:-1)}.disabled(index==nil || index==0)
            Button("Move later"){move(by:1)}.disabled(index==nil || index==order.count-1)
        }
    }
    private func move(by offset: Int) {
        if sidebar {model.moveSidebar(session.id,by:offset)}
        else {model.moveInWorkspace(session.id,by:offset)}
    }
}
