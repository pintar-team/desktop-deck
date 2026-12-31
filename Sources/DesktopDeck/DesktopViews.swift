import SwiftUI
import AppKit
import DeckCore

struct SidebarRow: View {
    @ObservedObject var session: DesktopSession
    let selected: Bool
    var body: some View {
        HStack(spacing:8) {
            ConnectionMark(state:session.indicator,tint:session.tint)
            VStack(alignment:.leading,spacing:2) {
                Text(session.profile.name).fontWeight(selected ? .semibold:.regular).foregroundStyle(session.tint).lineLimit(1)
                HStack(spacing:4) {
                    Text(session.isOnline ? session.profile.group:session.connectionSummary).font(.system(size:10)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength:0)
                    HostMetricsReadout(session:session,sidebar:true).layoutPriority(1)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.vertical,4).padding(.horizontal,4).background(selected ? session.tint.opacity(0.12):.clear,in:RoundedRectangle(cornerRadius:4)).help(session.tooltip)
    }
}
struct DesktopTile: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var gridReorder = true
    @State private var hovering=false
    @State private var dropTarget=false
    @State private var visibilityID = UUID()
    @State private var previewVisible = false
    var body: some View {
        GeometryReader { geo in
            let shortcuts = session.profile.usesSSH && geo.size.width >= 106 && geo.size.height >= 62
            let showDesktop = session.profile.hasVNC && (hovering || session.previewsTerminal) && geo.size.width >= 150
            ZStack(alignment:.topLeading) {
                Button(action:open) {
                    ZStack {
                        Color.black
                        if !session.previewsTerminal {RemoteSurface(session:session,interactive:false).allowsHitTesting(false)}
                        else if previewVisible || (gridReorder && (model.workspace.gridMode ?? 0) == 0) {
                            TerminalPreview(tab: session.selectedTab, tint: session.tint).allowsHitTesting(false)
                        }
                        if session.previewIndicator != .online {Color.black.opacity(0.32).allowsHitTesting(false)}
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Open \(session.profile.name)")
                if let request = session.previewKey, geo.size.height >= 48 {
                    SSHUnlockButton(model: model, request: request)
                        .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !session.previewsTerminal && session.frame==nil {
                    VStack(spacing:8) {
                        if geo.size.height>=92 {Image(systemName:"display").font(.system(size:26,weight:.light)).foregroundStyle(session.tint.opacity(0.5)).allowsHitTesting(false)}
                        if session.desired && !session.needsAction {ProgressView().controlSize(.small).allowsHitTesting(false)}
                        if geo.size.height>=48 && (session.needsAction || !session.desired) {Button(session.needsAction ? "Try again":"Connect"){model.connect(session)}.buttonStyle(.bordered).controlSize(.small)}
                    }.padding(.top,geo.size.height<92 ? 16:0).frame(minWidth:0,maxWidth:.infinity,minHeight:0,maxHeight:.infinity)
                }
            }.frame(width:geo.size.width,height:geo.size.height).clipped()
                .overlay {TileChrome(session:session,emphasized:model.focused?.id==session.id || dropTarget,gridReorder:gridReorder,open:open, controlsWidth: shortcuts ? (showDesktop ? 68 : 43) : 0)}
                .overlay {
                    if shortcuts {
                        ConnectionShortcuts(session: session, model: model, showDesktop: showDesktop)
                    }
                }
                .onHover { hovering = $0 }
                .dropDestination(for:String.self) {items,location in guard gridReorder,let value=items.first,let source=UUID(uuidString:value) else {return false};return model.moveInWorkspace(source,relativeTo:session.id,after:location.x>geo.size.width/2)} isTargeted:{dropTarget=gridReorder && $0}
                .contextMenu {ConnectionActions(session:session,model:model);Divider();Button("Show terminals"){model.showTerminalGrid(session)}.disabled(!session.profile.usesSSH);Button("New terminal"){_=model.openTerminal(session)}.disabled(!session.profile.usesSSH);Button("Edit connection"){model.editProfile(session)};Button("Duplicate connection"){model.duplicateProfile(session)};ConnectionOrderMenu(session:session,model:model);ProfileColorMenu(session:session,model:model)}
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    previewVisible = visible
                    model.preview(visibilityID, shows: visible ? session.id : nil)
                }
                .onDisappear { model.preview(visibilityID, shows: nil) }
                .help(session.previewTooltip)
        }
    }
    private func open() { model.openPreview(session) }
}
struct DesktopPanel: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var quickControls: WorkspaceQuickControls?
    var body: some View {
        GeometryReader { geometry in VStack(spacing:0) {
            if model.viewMode.showsDesktop {
                ZStack {
                    Color.black;RemoteSurface(session:session,interactive:true,focusRequest:model.keyboardFocus(for:session.id))
                    if !session.active {
                        if session.frame==nil {
                            VStack(spacing:10) {
                                Image(systemName:"display").font(.system(size:30,weight:.light)).foregroundStyle(session.tint.opacity(0.6))
                                if session.desired && !session.needsAction {ProgressView().controlSize(.small)}
                                connectionBanner
                            }.frame(maxWidth:440).padding(16)
                        } else {VStack {Spacer();connectionBanner.padding(9).background(DeckTheme.panel.opacity(0.96),in:RoundedRectangle(cornerRadius:6)).padding(12)}.frame(maxWidth:520)}
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if model.viewMode.showsTerminal {TerminalPanel(session:session,model:model,splitAvailable:model.viewMode == .split ? geometry.size.height:nil, quickControls:model.viewMode == .terminal ? quickControls:nil)}
        }.frame(width:geometry.size.width,height:geometry.size.height) }.onDisappear{session.releaseInput()}
    }
    private var connectionBanner: some View {
        Group {
            if session.frame==nil {
                VStack(spacing:10) {connectionStatus;connectionButton}.multilineTextAlignment(.center)
            } else {HStack(spacing:8) {connectionStatus;connectionButton}}
        }.buttonStyle(.borderless)
    }
    private var connectionStatus: some View {
        VStack(alignment:session.frame==nil ? .center:.leading,spacing:2) {
            Text(session.connectionSummary).font(.caption.weight(.medium)).lineLimit(1)
            if !session.lastError.isEmpty {Text(session.lastError).font(.caption2).foregroundStyle(.secondary).lineLimit(2).help(session.lastError)}
        }
    }
    private var connectionButton: some View {
        HStack(spacing: 10) {
            if let request = session.sshRequest { SSHUnlockButton(model: model, request: request) }
            Button(session.needsAction ? "Try again":session.desired ? "Retry now":"Connect"){model.connect(session)}
        }.fixedSize()
    }
}
struct TerminalPanel: View {
    @ObservedObject var session: DesktopSession
    @ObservedObject var model: WorkspaceModel
    var splitAvailable: CGFloat?
    var quickControls: WorkspaceQuickControls?
    @State private var dragOrigin: CGFloat?
    @State private var closingTab: TerminalTab?
    @State private var editingTab: TerminalTab?
    @State private var editedName = ""
    private var fittedHeight: CGFloat? {
        guard let splitAvailable else {return nil}
        return CGFloat(SplitLayout.terminalHeight(preferred:session.terminalHeight,available:splitAvailable))
    }
    var body: some View {
        VStack(spacing:0) {
            if let splitAvailable {Color.clear.frame(height:SplitLayout.dividerHeight)
                .overlay(Rectangle().fill(DeckTheme.border).frame(height:1).allowsHitTesting(false))
                .contentShape(Rectangle()).cursorResize().gesture(DragGesture(minimumDistance:0,coordinateSpace:.global).onChanged{v in
                let origin=dragOrigin ?? SplitLayout.terminalHeight(preferred:session.terminalHeight,available:splitAvailable)
                dragOrigin=origin;session.terminalHeight=SplitLayout.terminalHeight(preferred:origin-v.translation.height,available:splitAvailable)
            }.onEnded{_ in dragOrigin=nil})}
            navigator.zIndex(1)
            Group {
                if model.showsTerminalGrid || selected == nil {
                    TerminalGrid(model: model, connection: session) { _, tab in tabActions(tab) }
                        .id(session.id)
                } else if let tab = selected {
                    TerminalSurface(tab: tab, focusRequest: model.keyboardFocus(for: session.id, terminal: tab.id))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        // Keep the terminal background below the navigator even in full screen.
                        .background(Color(nsColor: DeckTerminalView.background), ignoresSafeAreaEdges: [])
                        .clipped()
                        .overlay { TerminalRecovery(tab: tab, model: model) }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).frame(height:fittedHeight)
        }
        .alert("Rename terminal", isPresented: Binding(get: { editingTab != nil }, set: { if !$0 { editingTab = nil } }),
               presenting: editingTab) { tab in
            TextField("Automatic title", text: $editedName)
            Button("Save") {
                tab.rename(editedName)
                model.persist()
                if session.selectedTerminal == tab.id { model.requestKeyboardFocus(terminal: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Close terminal?",isPresented:Binding(get:{closingTab != nil},set:{if !$0 {closingTab=nil}}),presenting:closingTab) { tab in
            if tab.serverTarget == nil {
                Button("End and Close",role:.destructive) {close(tab,endSession:true)}
            }
            if tab.mayHaveTmuxSession {Button("Close Tab Only") {close(tab,endSession:false)}}
            Button("Cancel",role:.cancel) {}
        } message: { tab in
            Text(tab.serverTarget != nil ? "Closing this tab leaves the server terminal and other clients connected." : tab.mayHaveTmuxSession
                 ? "Close Tab Only leaves the tmux session running on the server and removes this tab."
                 : "Closing the tab ends its SSH shell.")
        }
    }
    private var navigator: some View {
        let grid = model.showsTerminalGrid || selected == nil
        let count = session.terminals.count
        return HStack(spacing: 2) {
            Button { model.toggleTerminalGrid() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.grid.2x2")
                    Text("\(count)").monospacedDigit()
                }
                .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 7).frame(height: 22)
                .background(session.tint.opacity(grid ? 0.21 : 0.07), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
            }
            .help(grid ? "Return to selected terminal · ⌥⌘G" : "Show connection terminals · ⌥⌘G")
            .accessibilityLabel("Connection terminals")
            if grid {
                Text(quickControls == nil ? "Terminals" : session.profile.name).fontWeight(.semibold).lineLimit(1).padding(.leading, 5)
                if session.profile.hasVNC, quickControls == nil {
                    Button { model.setViewMode(.desktop, focusKeyboard: true) } label: { actionIcon("display") }
                        .help("Show desktop")
                }
                Spacer(minLength: 0)
                TerminalColumns()
            } else if let tab = selected {
                let index = session.terminals.firstIndex(where: { $0 === tab }) ?? 0
                if count > 1 {
                    Button { model.cycleTerminal(by: -1) } label: { actionIcon("chevron.left") }
                        .help("Previous terminal · ⇧⌘[")
                    Button { model.cycleTerminal(by: 1) } label: { actionIcon("chevron.right") }
                        .help("Next terminal · ⇧⌘]")
                }
                TerminalTitle(tab: tab, number: index + 1, session: session, select: select)
                    .contextMenu { tabActions(tab) }
                Button { requestClose(tab) } label: { actionIcon("xmark") }
                    .disabled(tab.isEnding).help("Close terminal")
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
            Button { model.terminalBrowser = session } label: { actionIcon("server.rack") }
                .help("Server Terminals").accessibilityLabel("Server Terminals")
            Button { _ = model.openTerminal(session) } label: { actionIcon("plus") }
                .help("New terminal · ⌘T").accessibilityLabel("New terminal")
            if let tab = selected, !grid {
                Menu { tabActions(tab) } label: { actionIcon("ellipsis") }
                    .disabled(tab.isEnding).help("Terminal actions")
            }
            if let quickControls {
                Rectangle().fill(DeckTheme.border).frame(width: 1, height: 16)
                quickControls
            }
        }
        .buttonStyle(.plain).menuStyle(.borderlessButton).menuIndicator(.hidden)
        .foregroundStyle(session.tint).padding(.horizontal, 4)
        .frame(height: SplitLayout.tabBarHeight).background(DeckTheme.panel, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Rectangle().fill(DeckTheme.border).frame(height: 1).allowsHitTesting(false) }
    }
    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .medium))
            .frame(width: 26, height: 26).contentShape(Rectangle())
    }
    @ViewBuilder private func tabActions(_ tab: TerminalTab) -> some View {
        Text(tab.status)
        Divider()
        Button("Rename…") { editedName = tab.customTitle ?? ""; editingTab = tab }
        if selected === tab, !model.showsTerminalGrid, tab.persistent, tab.isOnline {
            Button("Fit Terminal to Window") { tab.view.fitSharedTerminal() }
        }
        Button("Refresh display") { tab.view.refreshDisplay() }
        Divider()
        Button("Reconnect") { tab.connect() }
        Button("Detach") { tab.detach() }.disabled(!tab.desired)
        Button("Close terminal…", role: .destructive) { requestClose(tab) }
    }
    private func select(_ tab: TerminalTab) {
        model.selectTerminal(tab.id, in: session)
    }
    private var selected: TerminalTab? {session.selectedTab}
    private func requestClose(_ tab: TerminalTab) {
        guard !tab.isEnding else { return }
        if tab.desired || tab.mayHaveTmuxSession {closingTab=tab}
        else {close(tab,endSession:false)}
    }
    private func close(_ tab: TerminalTab,endSession: Bool) {
        Task {
            let wasSelected = session.selectedTerminal == tab.id
            do {
                try await model.closeTerminal(tab, in: session, endSession: endSession)
                if wasSelected, session === model.focused, model.viewMode == .terminal, !model.showsTerminalGrid,
                   let next = session.selectedTab, NSApp.keyWindow === model.viewerWindow,
                   !(NSApp.keyWindow?.firstResponder is NSTextView), !next.view.ownsKeyboardFocus {
                    model.requestKeyboardFocus(terminal: true)
                }
            }
            catch {session.showFeedback("Couldn’t close terminal")}
        }
    }
}
private struct TabChoice: View {
    @ObservedObject var tab: TerminalTab
    let number: Int, selected: Bool
    let select: () -> Void
    var body: some View {
        Button(action: select) {
            if selected { Label(tab.label(number: number), systemImage: "checkmark") }
            else { Text(tab.label(number: number)) }
        }
    }
}

private struct TerminalTitle: View {
    @ObservedObject var tab: TerminalTab
    let number: Int
    let session: DesktopSession
    let select: (TerminalTab) -> Void
    var body: some View {
        let count = session.terminals.count
        HStack(spacing: 5) {
            ConnectionMark(state: tab.connection.indicator, tint: session.tint)
            Menu {
                ForEach(Array(session.terminals.enumerated()), id: \.element.id) { index, item in
                    TabChoice(tab: item, number: index + 1, selected: tab === item) { select(item) }
                }
            } label: {
                Text(tab.label(number: number)).lineLimit(1).truncationMode(.middle)
            }
            .menuIndicator(.visible).fixedSize(horizontal: false, vertical: true).help("Choose terminal")
            if !tab.profile.hasSameTerminalConnection(as: session.profile) {
                Text((tab.profile.sshUser.isEmpty ? "" : tab.profile.sshUser + "@") + tab.profile.sshHost)
                    .foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
            }
            if count > 1 {
                Text("\(number)/\(count)").monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }.font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 4).frame(height: 24).contentShape(Rectangle())
    }
}
private struct TerminalRecovery: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        if tab.connection.indicator == .offline && !tab.isEnding {
            Button { tab.connect(); model.requestKeyboardFocus(terminal: true) } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
            .controlSize(.small).padding(8)
            .background(DeckTheme.panel, in: RoundedRectangle(cornerRadius: 7))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: tab.outputRevision == 0 ? .center : .bottom)
        } else if tab.connection.indicator == .attention && !tab.isEnding {
            VStack(spacing: 8) {
                Text(tab.status).font(.caption).lineLimit(2).multilineTextAlignment(.center).help(tab.status)
                HStack {
                    if let request = tab.sshRequest { SSHUnlockButton(model: model, request: request) }
                    Button("Try again") { tab.connect() }
                }.controlSize(.small)
            }.padding(12).frame(maxWidth: 420).background(DeckTheme.panel, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
extension View {
    func cursorResize() -> some View {onHover{if $0 {NSCursor.resizeUpDown.push()}else{NSCursor.pop()}}}
}
