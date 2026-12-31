import SwiftUI
import DeckCore

extension ActivityReading {
    var hint: String {
        switch source {
        case .desktop:
            let rate=ByteCountFormatter.string(fromByteCount:Int64(perSecond),countStyle:.file)
            return perSecond == 0 ? "VNC · no incoming data":"VNC · \(rate)/s received"
        case .terminal: return perSecond == 0 ? "SSH · no terminal output":"SSH · \(perSecond) output batches/s"
        }
    }
    var unit: String {if case .desktop=source {return "bytes/s"};return "batches/s"}
}

private struct ActivityBars: View {
    let reading: ActivityReading, tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(alignment:.bottom,spacing:2) {
            ForEach(0..<5) { index in
                RoundedRectangle(cornerRadius:0.75).fill(index < reading.segments ? tint:.white.opacity(0.36))
                    .frame(width:3,height:CGFloat(4+index*2))
            }
        }.shadow(color:.black.opacity(0.75),radius:1)
            .animation(reduceMotion ? nil:.easeOut(duration:0.16),value:reading.segments)
    }
}

struct ConnectionMark: View {
    let state: ConnectionIndicator, tint: Color
    var body: some View {
        Group {
            switch state {
            case .online: Circle().fill(tint).frame(width:6,height:6)
            case .offline: Circle().strokeBorder(.white.opacity(0.74),lineWidth:1.3).frame(width:7,height:7)
            case .connecting: Circle().trim(from:0.08,to:0.79).stroke(.yellow,style:StrokeStyle(lineWidth:1.5,lineCap:.round)).rotationEffect(.degrees(-90)).frame(width:7,height:7)
            case .attention: Image(systemName:"xmark").font(.system(size:8,weight:.bold)).foregroundStyle(.orange)
            }
        }.frame(width:9,height:9).accessibilityLabel(label)
    }
    private var label: String {
        switch state {case .online:return "Connected";case .offline:return "Disconnected";case .connecting:return "Connecting";case .attention:return "Needs attention"}
    }
}

struct TileChrome: View {
    @ObservedObject var session: DesktopSession
    let emphasized: Bool, gridReorder: Bool, open: ()->Void
    var controlsWidth: CGFloat = 0
    struct TerminalBadge {
        let title: String
        let indicator: ConnectionIndicator
        let status: String
        let shared: Bool
        let previousHost: String?
    }
    var terminal: TerminalBadge?
    private var indicator: ConnectionIndicator { terminal?.indicator ?? session.previewIndicator }
    @Environment(\.displayScale) private var scale
    var body: some View {
        GeometryReader { geo in
            let size=geo.size
            let inset: CGFloat=size.width>=160 ? 7:4
            let footer=terminal == nil && size.height>=48 && size.width>=44 && (session.activity != nil || session.showsMetricData)
            ZStack {
                VStack(spacing:0) {
                    LinearGradient(colors:[.black.opacity(0.82),.clear],startPoint:.top,endPoint:.bottom).frame(height:min(37,size.height*0.48))
                    Spacer(minLength:0)
                    if footer {LinearGradient(colors:[.clear,.black.opacity(0.8)],startPoint:.top,endPoint:.bottom).frame(height:min(28,size.height*0.44))}
                }.allowsHitTesting(false)
                VStack(alignment:.leading,spacing:0) {
                    if gridReorder { header(size:size,inset:inset).onDrag{NSItemProvider(object:session.id.uuidString as NSString)} }
                    else { header(size:size,inset:inset) }
                    Spacer(minLength:0)
                    if footer {
                        HStack(spacing:4) {
                            ViewThatFits(in:.horizontal) {HostMetricsReadout(session:session).fixedSize();Color.clear.frame(width:0,height:0)}
                            Spacer(minLength:0)
                            if let activity=session.activity {ActivityBars(reading:activity,tint:session.tint).fixedSize().layoutPriority(1)}
                        }.padding(.horizontal,inset).padding(.bottom,inset).allowsHitTesting(false)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Rectangle().strokeBorder(borderColor,lineWidth:emphasized ? 2:1/max(1,scale)).allowsHitTesting(false)
            }.clipped()
        }
    }
    private func header(size: CGSize,inset: CGFloat) -> some View {
        HStack(spacing:5) {
            ConnectionMark(state:indicator,tint:session.tint)
            if terminal == nil && session.previewsTerminal && session.profile.hasVNC {
                Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(session.tint)
            }
            Text(terminal?.title ?? session.profile.name)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(session.tint)
                .lineLimit(1).truncationMode(.middle)
            if terminal?.shared == true {
                Image(systemName: "person.2").font(.system(size: 10)).foregroundStyle(session.tint)
            }
            if let host = terminal?.previousHost {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(host).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
            } else if indicator != .online && size.width-controlsWidth>=175 {
                Text(terminal?.status ?? session.previewSummary)
                    .font(.system(size:10,weight:.medium)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
            }
        }.padding(inset).padding(.trailing, controlsWidth).shadow(color:.black,radius:1,y:1).contentShape(Rectangle()).onTapGesture(perform:open)
    }
    private var borderColor: Color {
        if emphasized {return session.tint}
        switch indicator {
        case .offline:return .white.opacity(0.28)
        case .attention:return .orange.opacity(0.75)
        case .connecting,.online:return session.tint.opacity(0.55)
        }
    }
}

struct ConnectionShortcuts: View {
    @ObservedObject var session: DesktopSession
    let model: WorkspaceModel
    let showDesktop: Bool
    var body: some View {
        HStack(spacing: 0) {
            if session.profile.hasVNC && showDesktop {
                Button { model.setViewMode(.desktop, for: session, focusKeyboard: true) } label: {
                    Image(systemName: "display").frame(width: 25, height: 22).contentShape(Rectangle())
                }.help("Show desktop").accessibilityLabel("Show desktop")
            }
            Button { model.showTerminalGrid(session) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "terminal")
                    Text("\(session.terminals.count)").monospacedDigit()
                }.padding(.horizontal, 6).frame(height: 22).contentShape(Rectangle())
            }
            .help("Show terminals for \(session.profile.name)")
            .accessibilityLabel("Show terminals for \(session.profile.name)")
        }
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(session.tint)
        .buttonStyle(.plain)
        .background(DeckTheme.panel.opacity(0.90), in: RoundedRectangle(cornerRadius: 4))
        .padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

struct OverviewSwitch: View {
    @ObservedObject var model: WorkspaceModel
    var vertical = false
    var compact = false
    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 2))
        layout {
            item("square.grid.2x2", "Connections", model.visible.count, terminals: false)
            item("terminal", "Terminals", model.terminalCount, terminals: true)
        }.fixedSize()
    }

    private func item(_ icon: String, _ title: String, _ count: Int, terminals: Bool) -> some View {
        let active = model.viewMode == .overview && model.showsAllTerminals == terminals
        let tint = model.focused?.tint ?? DeckTheme.accent
        return Button {
            if terminals { model.showTerminalGrid() } else { model.setViewMode(.overview) }
        } label: {
            let layout = vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
            layout {
                Image(systemName: icon).font(.system(size: vertical ? 13 : 11))
                if !vertical && !compact { Text(title) }
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(active || vertical ? tint : Color.white.opacity(0.76))
            .padding(.horizontal, vertical ? 0 : 7)
            .frame(width: vertical ? 46 : nil, height: vertical ? 56 : 23)
            .background(tint.opacity(active ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("All " + title.lowercased())
            .accessibilityLabel("All " + title.lowercased()).accessibilityValue(String(count))
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}
