import SwiftUI

struct TerminalPreview: View {
    let tab: TerminalTab?
    let tint: Color
    var detailed = false
    @Environment(\.displayScale) private var scale
    @State private var bitmap: Thumbnail?

    var body: some View {
        GeometryReader { geo in
            let bottom: CGFloat = detailed ? 5 : 20
            let geometry = PreviewGeometry(width: Int((geo.size.width - 12) * scale),
                                           height: Int((geo.size.height - 24 - bottom) * scale),
                                           detailed: detailed)
            ZStack {
                if let bitmap, bitmap.tab == tab?.id {
                    Color(cgColor: bitmap.background)
                    Image(decorative: bitmap.image, scale: 1)
                        .renderingMode(.original).resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: detailed ? .topLeading : .center)
                        .padding(.horizontal, 6).padding(.top, 24).padding(.bottom, bottom)
                } else {
                    Color(nsColor: DeckTerminalView.background)
                    Image(systemName: "terminal").font(.system(size: 28, weight: .light))
                        .foregroundStyle(tint.opacity(0.5))
                }
            }
            .task(id: RenderRequest(tab: tab?.id, geometry: geometry), priority: .utility) {
                guard let tab else { bitmap = nil; return }
                // During live resize keep scaling the old image until the tile settles.
                if bitmap?.tab == tab.id { try? await Task.sleep(for: .milliseconds(90)) }
                var last: Thumbnail?
                while !Task.isCancelled {
                    let view = tab.view
                    // Local scrollback can move without any output from the PTY.
                    let scroll = view.window == nil ? nil : view.scrollPosition
                    if let result = await PreviewRenderer.shared.render(view, timing: view.timing, tab: tab.id,
                                                                       after: last, geometry: geometry, scroll: scroll) {
                        guard !Task.isCancelled else { return }
                        guard tab.view === view else { continue }
                        if bitmap?.image !== result.image { bitmap = result }
                        last = result
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }
}

private struct RenderRequest: Equatable {
    let tab: UUID?
    let geometry: PreviewGeometry
}

private struct PreviewKey: Equatable, Sendable {
    let source: ObjectIdentifier
    let revision, columns, rows: Int
    let scroll: Double?
}

private struct Thumbnail: Sendable {
    let tab: UUID
    let key: PreviewKey
    let image: CGImage
    let background: CGColor
    let cache: RasterCache?
}

// Serialize only visible tile work. Never mount, resize or redirect the live terminal.
private actor PreviewRenderer {
    static let shared = PreviewRenderer()

    func render(_ view: DeckTerminalView, timing: TerminalTiming, tab: UUID, after last: Thumbnail?,
                geometry: PreviewGeometry, scroll: Double?) -> Thumbnail? {
        guard !Task.isCancelled else { return nil }
        let size = view.terminalDimensions
        let key = PreviewKey(source: ObjectIdentifier(view), revision: timing.revision,
                             columns: size.cols, rows: size.rows, scroll: scroll)
        guard key != last?.key, size.cols > 0, size.rows > 0,
              let snapshot = view.terminalContentSnapshot(region: .viewport) else { return nil }
        return autoreleasepool {
            let raster = TerminalRaster(snapshot)
            let cache = last?.key.source == key.source ? last?.cache : nil
            guard let image = raster.draw(geometry, reusing: cache) else { return nil }
            return Thumbnail(tab: tab, key: key, image: image, background: raster.background,
                             cache: raster.cache)
        }
    }
}
