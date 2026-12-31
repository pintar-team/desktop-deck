import SwiftUI
import AppKit
import DeckCore

struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var editPreset=false
    @State private var terminalFilter = ""
    @AppStorage("showThumbnails") private var showThumbnails=false
    @AppStorage("previewSmoothing") private var previewSmoothing=true
    @AppStorage("showHostMetrics") private var showHostMetrics=true
    @AppStorage("chromeMode") private var chromeMode="normal"
    @AppStorage("sidebarVisible") private var sidebarVisible=true
    @AppStorage("sidebarWidth") private var savedSidebarWidth=205.0
    @State private var resizingSidebarWidth: Double?
    @State private var revealChrome=false
    @State private var pinnedChrome=false
    @State private var fullScreenTopInset: CGFloat=0
    @State private var hideTask: Task<Void,Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var toolbarVisible: Bool {chromeMode=="normal" || revealChrome}
    private var activeTint: Color {model.focused?.tint ?? DeckTheme.accent}
    private var sidebarWidth: Double {SidebarResizeHandle.clamp(resizingSidebarWidth ?? savedSidebarWidth)}
    var body: some View {
      GeometryReader { geometry in
        let contentWidth=max(0,geometry.size.width-(sidebarVisible ? sidebarWidth+6:0))
        HStack(spacing:0) {
            if sidebarVisible {
                sidebar.frame(width:sidebarWidth)
                SidebarResizeHandle(width:sidebarWidth,change:{width in
                    var transaction=Transaction();transaction.disablesAnimations=true
                    withTransaction(transaction){resizingSidebarWidth=width}
                },finish:{width in savedSidebarWidth=width;resizingSidebarWidth=nil})
                    .frame(width:6).frame(maxHeight:.infinity)
                    .background(DeckTheme.panel)
                    .overlay(Rectangle().fill(DeckTheme.border.opacity(0.8)).frame(width:1).allowsHitTesting(false))
            }
            VStack(spacing:0) {
                if toolbarVisible {
                    toolbar.zIndex(2).transition(.move(edge:.top).combined(with:.opacity))
                }
                if !model.error.isEmpty {errorBanner}
                content.clipped().zIndex(0)
            }.frame(width:contentWidth,height:geometry.size.height)
                .background(DeckTheme.background)
        }.frame(width:geometry.size.width,height:geometry.size.height,alignment:.leading)
      }
        .overlay(alignment:.topTrailing) {
            if !toolbarVisible && model.viewMode != .terminal {
                quickControls
                    .background(DeckTheme.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 5))
                    .padding(4)
            }
        }
        .overlay(alignment: .top) {
            if !toolbarVisible && model.viewMode.showsDesktop {
                Color.clear.frame(height: 5).contentShape(Rectangle())
                    .onHover { inside in
                        guard inside, NSEvent.pressedMouseButtons == 0 else { return }
                        withAnimation { revealChrome = true }
                    }
                    .padding(.trailing, 115)
            }
        }
        .padding(.top,model.isFullScreen ? fullScreenTopInset:0)
        .background(WindowBackdrop(updateLayout:{window,fullScreen,inset in
            if model.viewerWindow !== window {model.viewerWindow=window;model.updateRenderingRates()}
            if model.isFullScreen != fullScreen {model.isFullScreen=fullScreen}
            if fullScreenTopInset != inset {fullScreenTopInset=inset}
        }))
        .tint(activeTint)
        .ignoresSafeArea(.container,edges:.top).toolbarVisibility(.hidden,for:.windowToolbar)
        .windowToolbarFullScreenVisibility(.onHover)
        .animation(reduceMotion ? nil:.smooth(duration:0.18),value:toolbarVisible)
        .overlay(alignment:.bottom) {if let s=model.focused {FeedbackToast(session:s).padding(.bottom,14)}}
        .onChange(of:chromeMode){_,_ in revealChrome=false;pinnedChrome=false;hideTask?.cancel()}
        .onChange(of: model.showsAllTerminals) { _, _ in terminalFilter = "" }
        .onChange(of: toolbarVisible) { _, visible in if !visible { terminalFilter = "" } }
        .sheet(item:$model.sshRequest){SSHUnlockSheet(model:model,request:$0)}
        .sheet(item:$model.profileDraft){ProfileEditor(model:model,profile:$0.profile,duplicateSource:$0.duplicateSource)}
        .sheet(item: $model.terminalBrowser, onDismiss: {
            if model.viewMode.showsTerminal { model.requestKeyboardFocus(terminal: true) }
        }) { ServerTerminalBrowser(session: $0, model: model) }
        .sheet(isPresented:$editPreset){WorkspacePresetEditor(model:model)}
    }
    private var quickControls: WorkspaceQuickControls {
        WorkspaceQuickControls(model: model, toggleSidebar: { sidebarVisible.toggle() }) {
            hideTask?.cancel()
            pinnedChrome = true
            withAnimation { revealChrome = true }
        }
    }

    private var content: some View {
        Group {
            if model.visible.isEmpty {
                ContentUnavailableView("Your remote workspace",systemImage:"display.2",description:Text("Add connections and choose a workspace."))
            } else if model.viewMode == .overview {
                if model.showsAllTerminals {
                    TerminalGrid(model: model, connection: nil, filter: terminalFilter) { session, tab in
                        Button("Open terminal") { model.selectTerminal(tab.id, in: session) }
                        Button("Show connection terminals") { model.showTerminalGrid(session) }
                    }
                } else { CompactGrid(model:model) }
            } else if let s=model.focused {
                VStack(spacing:0) {
                    DesktopPanel(session:s,model:model, quickControls: toolbarVisible ? nil : quickControls)
                    if showThumbnails { filmstrip }
                }
            }
        }.frame(minWidth:0,maxWidth:.infinity,minHeight:0,maxHeight:.infinity)
    }
    private var filmstrip: some View {
        let sessions = model.visible
        let byID = Dictionary(uniqueKeysWithValues:sessions.map{($0.id,$0)})
        return HStack(spacing: 0) {
            OverviewSwitch(model: model, vertical: true)
                .background(DeckTheme.panel)
                .overlay(Rectangle().fill(DeckTheme.border).frame(height: 1).allowsHitTesting(false))
            ReorderLane(axis:.horizontal,extent:180,ids:sessions.map(\.id),tint:activeTint,
                        reorder:model.moveFilmstrip, selectedID:model.focused?.id) { id in
                if let session=byID[id] {DesktopTile(session:session,model:model,gridReorder:false)}
            }.id(model.workspace.id)
        }.frame(height:112).background(DeckTheme.background)
    }
    private var sidebar: some View {
        let sessions = model.sidebarSessions
        let byID = Dictionary(uniqueKeysWithValues:sessions.map{($0.id,$0)})
        return VStack(spacing:0) {
            TextField("Find connections",text:$model.search).textFieldStyle(.roundedBorder)
                .padding(.horizontal,8).padding(.top,8).padding(.bottom,5)
            ReorderLane(axis:.vertical,extent:38,ids:sessions.map(\.id),tint:activeTint,reorder:model.moveSidebar) { id in
                if let s=byID[id] {
                    Button {
                        model.updateWorkspace{if !$0.profiles.contains(s.id){$0.profiles.append(s.id)};$0.focused=s.id}
                        model.openPreview(s)
                    } label: {
                        SidebarRow(session:s,selected:model.focused?.id==s.id).frame(maxHeight:.infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain).contextMenu {
                            ConnectionActions(session:s,model:model)
                            Divider();Button("Edit connection"){model.editProfile(s)};Button("Duplicate connection"){model.duplicateProfile(s)};ConnectionOrderMenu(session:s,model:model,sidebar:true);ProfileColorMenu(session:s,model:model)
                            Button("Remove connection",role:.destructive){model.delete(s)}
                    }
                }
            }.padding(.horizontal,6)
            HStack {
                Button {model.editProfile()} label:{Label("Connection",systemImage:"plus")}
                Spacer();Text("\(model.sessions.filter(\.isOnline).count) online").font(.caption).foregroundStyle(.secondary)
            }.buttonStyle(.borderless).padding(9)
        }.background(DeckTheme.panel)
    }
    private var toolbar: some View {
        HStack(spacing:5) {
            Button {sidebarVisible.toggle()} label:{Image(systemName:"sidebar.left")}.help("Connections sidebar")
            ModeButtons(mode:model.viewMode,supportsSSH:model.focused?.profile.usesSSH ?? false,supportsVNC:model.focused?.profile.hasVNC ?? false,tint:activeTint,select:{model.setViewMode($0,focusKeyboard:true)})
            GeometryReader { available in ScrollView(.horizontal,showsIndicators:false) {HStack(spacing:5) {
            if model.saved.workspaces.count>1 {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:2){ForEach(model.saved.workspaces){p in
                        Button {selectWorkspace(p)} label:{Text(p.name).lineLimit(1).padding(.horizontal,6).frame(height:22)
                            .background(p.id==model.saved.selectedWorkspace ? activeTint.opacity(0.16):.clear,in:RoundedRectangle(cornerRadius:3))}.buttonStyle(.plain)
                    }}.fixedSize()
                    Menu {ForEach(model.saved.workspaces){p in Button(p.name){selectWorkspace(p)}}} label:{Label("Workspaces",systemImage:"square.stack")}
                }.frame(maxWidth:min(220,available.size.width*0.3),alignment:.leading)
            }
            if model.viewMode == .overview {
                OverviewSwitch(model: model, compact: available.size.width < 510)
                if model.showsAllTerminals {
                    TerminalColumns()
                    TextField("Find terminal", text: $terminalFilter).textFieldStyle(.roundedBorder)
                        .frame(width: available.size.width < 360 ? 104 : 130)
                } else {
                Picker("Grid columns",selection:Binding(get:{model.workspace.gridMode ?? 0},set:{v in model.updateWorkspace{$0.gridMode=v}})) {
                    Text("Fit all").tag(0);ForEach([2,3,4,5],id:\.self){Text("\($0) × N").tag($0)}
                }.labelsHidden().fixedSize()
                }
                ToolbarDragSpace()
            } else if let s=model.focused {
                FocusedConnectionControls(session:s,model:model)
            }
            }.frame(minWidth:available.size.width,minHeight:30,alignment:.leading)}}
            Rectangle().fill(DeckTheme.border).frame(width:1,height:14).allowsHitTesting(false)
            Toggle(isOn:$showThumbnails){Image(systemName:"film")}.toggleStyle(.button).disabled(model.viewMode == .overview)
                .help("Show other desktops · independent of view mode")
            Button {model.saved.workspaces.append(WorkspacePreset(name:"Workspace \(model.saved.workspaces.count+1)",profiles:[]));model.saved.selectedWorkspace=model.saved.workspaces.last?.id;model.persist();editPreset=true} label:{Image(systemName:"plus")}.help("New workspace")
            Button {editPreset=true} label:{Image(systemName:"square.grid.2x2")}.help("Edit workspace connections and order")
            Menu {
                Toggle("Auto-hide toolbar · ⌘⇧I",isOn:Binding(get:{chromeMode != "normal"},set:{chromeMode=$0 ? "auto":"normal"}))
                Toggle("Soften preview transitions",isOn:$previewSmoothing)
                Toggle("Host CPU and disk · SSH",isOn:$showHostMetrics)
                Divider();Button("Import configuration…"){model.importConfigurationFile()};Button("Export configuration…"){model.exportConfiguration()}
                Divider();Button("Connect workspace"){model.visible.forEach(model.connectIfNeeded)}
                Button("Disconnect workspace"){model.visible.forEach{model.disconnect($0)}}
            } label:{Image(systemName:"ellipsis")}.help("Workspace actions and preferences")
            if chromeMode != "normal" {Button {revealChrome=false;pinnedChrome=false} label:{Image(systemName:"chevron.up")}.help("Hide toolbar")}
            Rectangle().fill(DeckTheme.border).frame(width:1,height:14).allowsHitTesting(false)
            HStack(spacing:5) {
                Button {NSApp.keyWindow?.miniaturize(nil)} label:{Image(systemName:"minus")}
                    .disabled(model.isFullScreen).help("Minimize window · ⌘M").accessibilityLabel("Minimize window")
                Button {model.toggleFullScreen()} label:{Image(systemName:model.isFullScreen ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right")}
                    .help("Full screen · ⌃⌘F").accessibilityLabel(model.isFullScreen ? "Exit full screen":"Enter full screen")
                Button {WindowBackdrop.requestClose(NSApp.keyWindow)} label:{Image(systemName:"xmark")}
                    .help("Close window · ⌘W").accessibilityLabel("Close window")
            }
        }.buttonStyle(.borderless).controlSize(.mini).font(.system(size:12))
            .foregroundStyle(activeTint).tint(activeTint)
            .padding(.horizontal,5).frame(height:30).background(DeckTheme.panel)
            .overlay(alignment:.bottom){activeTint.opacity(0.2).frame(height:1).allowsHitTesting(false)}
            .onHover {inside in
                hideTask?.cancel()
                if !inside && chromeMode != "normal" && !pinnedChrome {
                    hideTask=Task {
                        repeat {
                            try? await Task.sleep(nanoseconds:1_500_000_000)
                            guard !Task.isCancelled else {return}
                        } while model.keyboardMenuTracking || NSEvent.pressedMouseButtons != 0
                        withAnimation{revealChrome=false}
                    }
                }
            }
    }
    private func selectWorkspace(_ preset: WorkspacePreset) {
        model.switchWorkspace(to: preset.id)
    }
    private var errorBanner: some View {
        HStack {Text(model.error).font(.caption).textSelection(.enabled);Spacer();Button{model.error=""}label:{Image(systemName:"xmark")}}.padding(6).background(.orange.opacity(0.12))
    }
}

/// In terminal mode these controls share the terminal navigator. Floating
/// controls would cover the new-tab and actions buttons at the same corner.
struct WorkspaceQuickControls: View {
    @ObservedObject var model: WorkspaceModel
    let toggleSidebar: () -> Void
    let showToolbar: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if model.viewMode != .overview, let session = model.focused,
               session.profile.hasVNC, session.profile.usesSSH {
                let target: ViewMode = model.viewMode == .terminal ? .desktop : .terminal
                button(target.symbol, "Show " + target.title + " · ⌘⇧T") {
                    model.setViewMode(target, focusKeyboard: true)
                }
            }
            if model.viewMode == .overview && !model.showsAllTerminals {
                button("terminal", "All terminals") { model.showTerminalGrid() }
            } else {
                button("square.grid.2x2", "All connections") { model.setViewMode(.overview) }
            }
            button("sidebar.left", "Connections sidebar", action: toggleSidebar)
            button("chevron.down", "Show toolbar and view modes", action: showToolbar)
        }
        .fixedSize()
        .foregroundStyle(model.focused?.tint ?? DeckTheme.accent)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
