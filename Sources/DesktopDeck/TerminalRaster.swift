import AppKit
import CoreText
import SwiftTerm

struct PreviewGeometry: Equatable, Sendable {
    let width: Int
    let height: Int
    let detailed: Bool

    init(width: Int, height: Int, detailed: Bool) {
        // Bucket in backing pixels so a one-point resize doesn't start another render.
        self.width = (min(1920, max(1, width)) + 63) / 64 * 64
        self.height = (min(1088, max(1, height)) + 63) / 64 * 64
        self.detailed = detailed
    }
}

// One prior viewport per visible tile, never scrollback or an unbounded line cache.
struct RasterCache: Sendable {
    fileprivate let snapshot: TerminalContentSnapshot
    fileprivate let size: CGSize
    fileprivate let ends: [Int]
    fileprivate let image: CGImage

    fileprivate func matches(_ next: TerminalContentSnapshot) -> Bool {
        snapshot.dimensions == next.dimensions && snapshot.rows.count == next.rows.count &&
        snapshot.foregroundColor == next.foregroundColor && snapshot.backgroundColor == next.backgroundColor &&
        snapshot.palette == next.palette
    }
}

/// A single immutable viewport. All drawing runs on the preview actor.
final class TerminalRaster {
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let fonts: [CTFont] = [CTFontSymbolicTraits(), .boldTrait, .italicTrait, [.boldTrait, .italicTrait]].map {
        CTFontCreateCopyWithSymbolicTraits(font, 0, nil, $0, [.boldTrait, .italicTrait]) ?? font
    }
    private let snapshot: TerminalContentSnapshot
    private(set) var cache: RasterCache?
    private let foreground: CGColor
    let background: CGColor

    init(_ snapshot: TerminalContentSnapshot) {
        self.snapshot = snapshot
        foreground = (snapshot.foregroundColor ?? .defaultForeground).nsColor.cgColor
        background = (snapshot.backgroundColor ?? .defaultBackground).nsColor.cgColor
    }

    private func color(_ value: Attribute.Color, foreground isText: Bool, bold: Bool = false) -> CGColor {
        switch value {
        case .ansi256(let code):
            let index = Int(code) + (bold && code < 8 ? 8 : 0)
            if snapshot.palette.indices.contains(index) { return snapshot.palette[index].nsColor.cgColor }
        case .trueColor(let r, let g, let b):
            return CGColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1)
        case .defaultInvertedColor: return isText ? background : foreground
        case .defaultColor: break
        }
        return isText ? foreground : background
    }

    // Keep colored spaces, inverted status bars and the second half of wide characters.
    private func endColumn(_ cells: [TerminalCellSnapshot]) -> Int {
        guard let i = cells.lastIndex(where: { cell in
            let a = cell.attribute
            return (!cell.isBlank && cell.text != " ") || a.bg != .defaultColor ||
                !a.style.isDisjoint(with: [.inverse, .underline, .crossedOut])
        }) else { return 0 }
        return min(cells.count, i + max(1, cells[i].width))
    }

    private func grid(_ geometry: PreviewGeometry, _ ends: [Int]) -> CGSize {
        var cols = snapshot.dimensions.cols, count = snapshot.rows.count
        if geometry.detailed, let last = ends.lastIndex(where: { $0 > 0 }) {
            // Zoom into sparse output in stable steps without changing the PTY.
            cols = min(cols, max(64, ((ends.max() ?? 0) + 15) / 16 * 16))
            count = min(count, max(16, (last + 4) / 4 * 4))
        }
        return CGSize(width: cols * 8, height: count * 16)
    }

    func draw(_ geometry: PreviewGeometry, reusing previous: RasterCache? = nil) -> CGImage? {
        let rows = snapshot.rows
        guard snapshot.dimensions.cols > 0, !rows.isEmpty, !Task.isCancelled else { return nil }
        let base = previous.flatMap { $0.matches(snapshot) ? $0 : nil }
        var dirty = IndexSet()
        let ends = rows.indices.map { i in
            if let base, rows[i].cells == base.snapshot.rows[i].cells { return base.ends[i] }
            dirty.insert(i)
            return endColumn(rows[i].cells)
        }
        let size = grid(geometry, ends)
        let scale = min(2, CGFloat(geometry.width) / size.width, CGFloat(geometry.height) / size.height)
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        let reusable = base.flatMap { $0.size == size && $0.image.width == w && $0.image.height == h ? $0 : nil }
        if let reusable, dirty.isEmpty {
            cache = reusable
            return reusable.image
        }
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        if let reusable, dirty.count * 2 < rows.count, scale >= 0.125 {
            ctx.draw(reusable.image, in: bounds)
            // Fractional scales share edge pixels. Repaint the adjacent glyphs
            // inside a slightly wider clip, including when a line was erased.
            let bands = dirty.rangeView.map { range in
                let low = floor((size.height - CGFloat(range.upperBound * 16)) * scale) - 1
                let high = ceil((size.height - CGFloat(range.lowerBound * 16)) * scale) + 1
                return CGRect(x: 0, y: low, width: CGFloat(w), height: high - low)
            }
            ctx.clip(to: bands)
            for i in Array(dirty) {
                if i > 0 { dirty.insert(i - 1) }
                if i + 1 < rows.count { dirty.insert(i + 1) }
            }
        } else {
            dirty = IndexSet(integersIn: rows.indices)
        }
        ctx.setFillColor(background)
        ctx.fill(bounds)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setShouldSubpixelQuantizeFonts(false)
        for row in dirty where ends[row] > 0 {
            guard !Task.isCancelled else { return nil }
            let cells = rows[row].cells
            var start = 0
            let y = size.height - CGFloat(row + 1) * 16
            while start < ends[row] {
                let attr = cells[start].attribute
                var end = start + 1
                while end < ends[row], cells[end].attribute == attr { end += 1 }
                draw(cells[start..<end], attr, y: y, in: ctx)
                start = end
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        if rows.count <= 24576 / snapshot.dimensions.cols {
            cache = RasterCache(snapshot: snapshot, size: size, ends: ends, image: image)
        }
        return image
    }

    private var characters = [UniChar]()
    private var positions = [CGPoint]()
    private var glyphs = [CGGlyph]()

    private func draw(_ cells: ArraySlice<TerminalCellSnapshot>, _ attr: Attribute, y: CGFloat, in ctx: CGContext) {
        let flags = attr.style
        let inverse = flags.contains(.inverse), bold = flags.contains(.bold)
        let x = CGFloat(cells.startIndex) * 8, width = CGFloat(cells.count) * 8
        if inverse || attr.bg != .defaultColor {
            ctx.setFillColor(inverse ? color(attr.fg, foreground: true) : color(attr.bg, foreground: false))
            ctx.fill(CGRect(x: x, y: y, width: width, height: 16))
        }
        guard !flags.contains(.invisible) else { return }
        let ink = inverse ? color(attr.bg, foreground: false, bold: bold) : color(attr.fg, foreground: true, bold: bold)
        let font = Self.fonts[(bold ? 1 : 0) + (flags.contains(.italic) ? 2 : 0)]
        ctx.setFillColor(ink)
        if flags.contains(.dim) { ctx.setAlpha(0.5) }
        defer { if flags.contains(.dim) { ctx.setAlpha(1) } }

        // Batch ordinary glyphs at exact terminal columns. Shape multi-scalar
        // text and missing glyphs separately so fallback fonts cannot shift a row.
        characters.removeAll(keepingCapacity: true)
        positions.removeAll(keepingCapacity: true)
        for i in cells.indices {
            let cell = cells[i]
            guard cell.width > 0, !cell.isBlank, cell.text != " " else { continue }
            let point = CGPoint(x: CGFloat(i) * 8, y: y + 3)
            if cell.width == 1, cell.text.utf16.count == 1, let scalar = cell.text.utf16.first {
                characters.append(scalar)
                positions.append(point)
            } else {
                shape(cell.text, font: font, at: point, in: ctx)
            }
        }
        let n = characters.count
        if n > 0 {
            if glyphs.count < n { glyphs = Array(repeating: 0, count: n) }
            if !CTFontGetGlyphsForCharacters(font, characters, &glyphs, n) {
                for i in 0..<n where glyphs[i] == 0 {
                    shape(String(decoding: [characters[i]], as: UTF16.self), font: font, at: positions[i], in: ctx)
                    glyphs[i] = CTFontGetGlyphWithName(font, "space" as CFString)
                }
            }
            CTFontDrawGlyphs(font, glyphs, positions, n, ctx)
        }
        if flags.contains(.crossedOut) { ctx.fill(CGRect(x: x, y: y + 7, width: width, height: 1)) }
        if flags.contains(.underline) || attr.underlineStyle != .none {
            if let underline = attr.underlineColor { ctx.setFillColor(color(underline, foreground: true)) }
            ctx.fill(CGRect(x: x, y: y + 1, width: width, height: 1))
        }
    }

    private func shape(_ text: String, font: CTFont, at point: CGPoint, in ctx: CGContext) {
        let text = NSAttributedString(string: text, attributes: [.font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        ctx.saveGState()
        let matrix = ctx.textMatrix
        ctx.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        ctx.restoreGState()
        ctx.textMatrix = matrix
    }
}
