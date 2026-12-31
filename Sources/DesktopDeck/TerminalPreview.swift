import SwiftUI
import CoreText

struct TerminalPreview: View {
    @ObservedObject var session: DesktopSession
    @State private var bitmap: Thumbnail?

    var body: some View {
        Group {
            if let bitmap, bitmap.tab == session.selectedTerminal {
                Image(decorative: bitmap.image, scale: 1)
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(session.tint.opacity(0.9))
                    .padding(.horizontal, 6).padding(.top, 24).padding(.bottom, 20)
            } else {
                Image(systemName: "terminal").font(.system(size: 28, weight: .light))
                    .foregroundStyle(session.tint.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.selectedTerminal) {
            guard let tab = session.selectedTab else { bitmap = nil; return }
            var last: PreviewKey?
            while !Task.isCancelled {
                let view = tab.view
                // Scrolling a mounted terminal can move the viewport without new PTY output.
                let previous = view.window == nil ? last : nil
                if let result = await PreviewRenderer.shared.render(view, timing: view.timing, tab: tab.id, after: previous) {
                    guard !Task.isCancelled else { return }
                    guard tab.view === view else { continue }
                    bitmap = result
                    last = result.key
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct PreviewKey: Equatable, Sendable {
    let source: ObjectIdentifier
    let revision, columns, rows: Int
}

private struct Thumbnail: Sendable {
    let tab: UUID
    let key: PreviewKey
    let image: CGImage
}

// Only the visible grid is needed. Serialize thumbnail work so a whole wall
// of terminals cannot start a separate rasterization on every UI update.
private actor PreviewRenderer {
    static let shared = PreviewRenderer()

    func render(_ view: DeckTerminalView, timing: TerminalTiming, tab: UUID, after last: PreviewKey?) -> Thumbnail? {
        let size = view.terminalDimensions
        let key = PreviewKey(source: ObjectIdentifier(view), revision: timing.revision,
                             columns: size.cols, rows: size.rows)
        guard !Task.isCancelled, key != last, size.cols > 0, size.rows > 0 else { return nil }
        let lines = view.visibleRowsText(0..<size.rows)
        let width = CGFloat(size.cols) * 8, height = CGFloat(size.rows) * 16
        let scale = min(1, 1200 / width, 720 / height)
        guard !Task.isCancelled, let context = CGContext(data: nil, width: Int(ceil(width * scale)),
            height: Int(ceil(height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.scaleBy(x: scale, y: scale)
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        for (row, line) in lines.enumerated() where !line.isEmpty {
            let text = NSAttributedString(string: line, attributes: [.font: font])
            context.textPosition = CGPoint(x: 0, y: height - CGFloat(row * 16 + 13))
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        guard let image = context.makeImage() else { return nil }
        return Thumbnail(tab: tab, key: key, image: image)
    }
}
