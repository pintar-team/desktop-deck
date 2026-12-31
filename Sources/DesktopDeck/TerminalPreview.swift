import SwiftUI
import CoreText

struct TerminalPreview: View {
    let tab: TerminalTab?
    let tint: Color
    var detailWidth: Int?
    private var detailed: Bool { detailWidth != nil }
    private var pixels: Int {
        guard let detailWidth else { return 1200 }
        return min(1200, max(256, (detailWidth + 127) / 128 * 128))
    }
    @State private var bitmap: Thumbnail?

    var body: some View {
        Group {
            if let bitmap, bitmap.tab == tab?.id {
                Image(decorative: bitmap.image, scale: 1)
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(detailed ? Color.white.opacity(0.91) : tint.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: detailed ? .topLeading : .center)
                    .padding(.horizontal, 6).padding(.top, 24).padding(.bottom, detailed ? 5 : 20)
            } else {
                Image(systemName: "terminal").font(.system(size: 28, weight: .light))
                    .foregroundStyle(tint.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: RenderRequest(tab: tab?.id, pixels: pixels)) {
            guard let tab else { bitmap = nil; return }
            var last: PreviewKey?
            while !Task.isCancelled {
                let view = tab.view
                // Scrolling a mounted terminal can move the viewport without new PTY output.
                let previous = view.window == nil ? last : nil
                if let result = await PreviewRenderer.shared.render(view, timing: view.timing, tab: tab.id, after: previous, detailWidth: detailed ? pixels : nil) {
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

private struct RenderRequest: Equatable {
    let tab: UUID?
    let pixels: Int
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

    func render(_ view: DeckTerminalView, timing: TerminalTiming, tab: UUID, after last: PreviewKey?, detailWidth: Int?) -> Thumbnail? {
        let size = view.terminalDimensions
        let key = PreviewKey(source: ObjectIdentifier(view), revision: timing.revision,
                             columns: size.cols, rows: size.rows)
        guard !Task.isCancelled, key != last, size.cols > 0, size.rows > 0 else { return nil }
        let lines = view.visibleRowsText(0..<size.rows)
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        var output = [(Int, CTLine)]()
        var width = CGFloat(size.cols) * 8, height = CGFloat(size.rows) * 16
        // Zoom into sparse output in stable steps, without touching the actual PTY.
        // Measure the rendered text so wide characters and indentation stay visible.
        var usedWidth: CGFloat = 0
        for (row, line) in lines.enumerated() {
            guard !Task.isCancelled else { return nil }
            guard let end = line.lastIndex(where: { $0 != " " }) else { continue }
            let text = NSAttributedString(string: String(line[...end]), attributes: [.font: font])
            let run = CTLineCreateWithAttributedString(text)
            usedWidth = max(usedWidth, CTLineGetTypographicBounds(run, nil, nil, nil))
            output.append((row, run))
        }
        if detailWidth != nil, let lastRow = output.last?.0 {
            width = max(usedWidth, min(width, max(512, ceil(usedWidth / 128) * 128)))
            height = min(height, max(256, ceil(CGFloat(lastRow + 1) / 4) * 64))
        }
        let scale = min(1, CGFloat(detailWidth ?? 1200) / width, 720 / height)
        guard !Task.isCancelled, let context = CGContext(data: nil, width: Int(ceil(width * scale)),
            height: Int(ceil(height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.scaleBy(x: scale, y: scale)
        for (row, run) in output {
            context.textPosition = CGPoint(x: 0, y: height - CGFloat(row * 16 + 13))
            CTLineDraw(run, context)
        }
        guard let image = context.makeImage() else { return nil }
        return Thumbnail(tab: tab, key: key, image: image)
    }
}
