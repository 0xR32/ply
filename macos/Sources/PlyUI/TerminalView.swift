import AppKit
import CoreText
import PlyKit

private struct GlyphRun {
    let font: CTFont
    let color: CGColor
    var glyphs: [CGGlyph]
    var positions: [CGPoint]
    var cols: [Int]
}

private struct Deco {
    var x0: CGFloat
    var x1: CGFloat
    let kind: UInt8
    let color: CGColor
}

/// One row shaped once per content generation: background runs, glyphs snapped to the cell grid, and lines.
private struct RowDrawing {
    var bgs: [(x: CGFloat, w: CGFloat, color: CGColor)] = []
    var runs: [GlyphRun] = []
    var decos: [Deco] = []
}

/// A style resolved to what a row draws with; one per style and paint, since making these per character was most of a tab's first frame.
private struct Ink {
    let text: [NSAttributedString.Key: Any]
    let bg: CGColor?
    let decos: [(kind: UInt8, color: CGColor)]
}

private struct Screen {
    let top: UInt64
    let live: UInt64
    let base: UInt64
    let cols: Int
    let rows: [ReplicaRow?]
    let styles: [UInt16: Style]
    let cursor: Cursor
    let modes: Modes
}

/// A prompt's image where it was last drawn.
private struct Shown {
    let label: ImageLabel
    let picture: PromptImage
    let frame: CGRect
}

private let strike: UInt8 = 9
private let imagePad: CGFloat = 5

private extension ReplicaRow {
    var isBlank: Bool { cells.allSatisfy { $0.codepoint == 0 || $0.codepoint == 32 } }
}

/// A pane's terminal: paints the replica with CoreText and turns keys, the mouse and drops into C2 frames.
final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation {
    private weak var pane: PaneController?
    private let conn: DataConnection
    private var metrics: Metrics
    private var fonts: TermFonts
    private var palette: PlyKit.Palette
    private var cache: [UInt64: RowDrawing] = [:]
    private(set) var viewTop: UInt64?
    var selection: Selection?
    private var selecting = false
    private var linkPress: String?
    private var hoverLink: [Segment]?
    private var mouseCell: (UInt16, UInt16)?
    private var spread = Spread(blank: [], gaps: [], above: nil)
    /// How far the wheel went up over the rows that images pushed out at the top.
    private var lifted = 0
    private var shown: [Shown] = []
    private var hoverImage: ImageLabel?
    private var imagePress: ImageLabel?
    private var zoom: ZoomView?
    private var scrollAccum: CGFloat = 0
    private var cursorOn = true
    private var keyText: [String]?
    private var marked = ""
    private var blink: Timer?
    private var settles = false
    var focused = false {
        didSet { if focused != oldValue { cursorOn = true; needsDisplay = true } }
    }
    /// Keeps the pane's size whatever happens to the frame, showing the newest rows that fit, so that the program in it redraws nothing.
    var held = false {
        didSet {
            guard held != oldValue else { return }
            needsDisplay = true
            settles = !held
            if settles { needsLayout = true }
        }
    }
    /// Where the user stopped reading, and the words on the line drawn there.
    var mark: (line: UInt64, words: String)? {
        didSet { needsDisplay = true }
    }

    /// `pane` is nil for a picture of a pane, which takes no input and never sets its size.
    init(pane: PaneController?, conn: DataConnection, metrics: Metrics, fonts: TermFonts, palette: PlyKit.Palette) {
        self.pane = pane
        self.conn = conn
        self.metrics = metrics
        self.fonts = fonts
        self.palette = palette
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        wantsLayer = true
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        guard pane != nil else {
            held = true
            return
        }
        registerForDraggedTypes([.fileURL])
        let t = Timer(timeInterval: 0.53, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickBlink() }
        }
        RunLoop.main.add(t, forMode: .common)
        blink = t
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { pane != nil }
    override func hitTest(_ p: NSPoint) -> NSView? { held ? nil : super.hitTest(p) }

    private var padX: CGFloat { Self.padding(metrics).width }
    private var padY: CGFloat { Self.padding(metrics).height }

    private static func padding(_ m: Metrics) -> CGSize { CGSize(width: (m.cellW * 1.2).rounded(), height: (m.cellH * 0.4).rounded()) }

    /// The grid a terminal of `size` gets; nil when it is too small to show one.
    static func geometry(in size: CGSize, _ m: Metrics) -> Geometry? {
        guard size.width > m.cellW * 4, size.height > m.cellH * 2 else { return nil }
        let pad = padding(m)
        let cols = max(1, Int(((size.width - 2 * pad.width) / m.cellW).rounded(.down)))
        let rows = max(1, Int(((size.height - 2 * pad.height) / m.cellH).rounded(.down)))
        return Geometry(cols: UInt16(min(cols, 1000)), rows: UInt16(min(rows, 500)), cellWidth: UInt16(m.cellW.rounded()), cellHeight: UInt16(m.cellH.rounded()))
    }

    func stop() {
        blink?.invalidate()
        blink = nil
    }

    func restyle(metrics m: Metrics, fonts f: TermFonts, palette p: PlyKit.Palette) {
        let changed = m != metrics || p != palette || f !== fonts
        guard changed else { return }
        metrics = m
        fonts = f
        palette = p
        cache.removeAll()
        sendGrid()
        needsDisplay = true
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        sendGrid()
    }

    /// Runs after the views around it have their frames, so that letting go of a held size sends the final one only.
    override func layout() {
        super.layout()
        if settles {
            settles = false
            sendGrid()
        }
    }

    private func sendGrid() {
        guard !held, !settles, let g = Self.geometry(in: bounds.size, metrics) else { return }
        conn.ensureGrid(g)
    }

    private func tickBlink() {
        guard focused, window?.isKeyWindow == true else { return }
        let blinking = conn.withReplica { $0.cursor.visible && $0.cursor.blinking }
        if blinking || !cursorOn {
            cursorOn.toggle()
            needsDisplay = true
        }
    }

    // MARK: painting

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let theme = palette.theme
        ctx.setFillColor(theme.bg.cg)
        ctx.fill(bounds)
        let top = viewTop
        let frame: Screen? = conn.withReplica { r in
            guard r.hasScreen else { return nil }
            let live = r.firstLiveLine
            let t = min(max(top ?? live, r.scrollbackBase), live)
            return Screen(top: t, live: live, base: r.scrollbackBase, cols: Int(r.cols), rows: (0..<UInt64(r.rows)).map { r.row(atLine: t + $0) },
                         styles: r.styles, cursor: r.cursor, modes: r.modes)
        }
        guard let f = frame else { return }
        let m = metrics
        let strips = makeRoom(f)
        if !strips.isEmpty { ctx.clip(to: CGRect(x: 0, y: padY, width: bounds.width, height: CGFloat(f.rows.count) * m.cellH)) }
        if held, let last = f.rows.lastIndex(where: { $0?.isBlank == false }) {
            ctx.translateBy(x: 0, y: min(0, bounds.height - 2 * padY - CGFloat((spread.places[last] ?? last) + 1) * m.cellH))
        }
        let baseline = ((m.cellH - (m.ascent + m.descent)) / 2 + m.ascent).rounded()
        let sel = selection?.ordered
        var missing: UInt64?
        var next: [UInt64: RowDrawing] = [:]
        var inks: [UInt16: Ink] = [:]
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (y, row) in f.rows.enumerated() {
            let line = f.top + UInt64(y)
            guard let row else {
                if line < f.live, missing == nil { missing = line }
                continue
            }
            let d = cache[row.generation] ?? build(row, cols: f.cols, styles: f.styles, inks: &inks)
            next[row.generation] = d
            guard let ry = rowY(y) else { continue }
            if let room = strips[y], let b = d.bgs.first, b.x == 0 {
                ctx.setFillColor(b.color)
                ctx.fill(CGRect(x: padX, y: ry + m.cellH, width: b.w, height: room))
            }
            guard strips.isEmpty || ry >= padY else { continue }
            for b in d.bgs {
                ctx.setFillColor(b.color)
                ctx.fill(CGRect(x: padX + b.x, y: ry, width: b.w, height: m.cellH))
            }
            if let (s, e) = sel, (s.line...e.line).contains(line) {
                let from = line == s.line ? Int(s.col) : 0
                let to = line == e.line ? Int(e.col) : f.cols - 1
                if to >= from {
                    ctx.setFillColor(theme.selectionBg.cg)
                    ctx.fill(CGRect(x: padX + CGFloat(from) * m.cellW, y: ry, width: CGFloat(to - from + 1) * m.cellW, height: m.cellH))
                }
            }
            draw(d.runs, at: CGPoint(x: padX, y: ry + baseline), in: ctx)
            for deco in d.decos { draw(deco, rowY: ry, baseline: baseline, in: ctx) }
        }
        for s in shown { draw(s, in: ctx) }
        cache = next
        if let segs = hoverLink {
            ctx.setFillColor(theme.cursor.cg)
            for s in segs where s.line >= f.top && s.line < f.top + UInt64(f.rows.count) && s.last >= s.first {
                guard let y = rowY(Int(s.line - f.top)).map({ $0 + m.cellH - 1.5 }) else { continue }
                ctx.fill(CGRect(x: padX + CGFloat(s.first) * m.cellW, y: y, width: CGFloat(s.last - s.first + 1) * m.cellW, height: 1.5))
            }
        }
        if pane != nil { drawCursor(f, baseline: baseline, in: ctx) }
        if let mark { draw(mark, f, in: ctx) }
        if let missing { conn.fetchHistory(around: missing) }
    }

    private func draw(_ runs: [GlyphRun], at origin: CGPoint, in ctx: CGContext, only col: Int? = nil, color: CGColor? = nil) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        for run in runs {
            ctx.setFillColor(color ?? run.color)
            if let col {
                for i in run.cols.indices where run.cols[i] == col {
                    var g = run.glyphs[i]
                    var p = run.positions[i]
                    CTFontDrawGlyphs(run.font, &g, &p, 1, ctx)
                }
            } else {
                CTFontDrawGlyphs(run.font, run.glyphs, run.positions, run.glyphs.count, ctx)
            }
        }
        ctx.restoreGState()
    }

    private func draw(_ d: Deco, rowY: CGFloat, baseline: CGFloat, in ctx: CGContext) {
        let x0 = padX + d.x0, x1 = padX + d.x1
        let under = rowY + min(baseline + 2, metrics.cellH - 1.5)
        ctx.saveGState()
        ctx.setStrokeColor(d.color)
        ctx.setLineWidth(1)
        switch d.kind {
        case strike:
            let y = rowY + baseline - (metrics.ascent * 0.3).rounded() + 0.5
            ctx.strokeLineSegments(between: [CGPoint(x: x0, y: y), CGPoint(x: x1, y: y)])
        case 2:
            ctx.strokeLineSegments(between: [CGPoint(x: x0, y: under - 1), CGPoint(x: x1, y: under - 1),
                                             CGPoint(x: x0, y: under + 1), CGPoint(x: x1, y: under + 1)])
        case 3:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x0, y: under))
            var x = x0
            var up = true
            while x < x1 {
                let nx = min(x + 2, x1)
                path.addQuadCurve(to: CGPoint(x: nx, y: under), control: CGPoint(x: (x + nx) / 2, y: under + (up ? -2 : 2)))
                x = nx
                up.toggle()
            }
            ctx.addPath(path)
            ctx.strokePath()
        default:
            if d.kind == 4 { ctx.setLineDash(phase: 0, lengths: [1, 2]) }
            if d.kind == 5 { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.strokeLineSegments(between: [CGPoint(x: x0, y: under + 0.5), CGPoint(x: x1, y: under + 0.5)])
        }
        ctx.restoreGState()
    }

    /// "── you left here 9 min ago ────" on the blank row beside the mark, else on the edge between its rows with the words to the right.
    private func draw(_ mark: (line: UInt64, words: String), _ f: Screen, in ctx: CGContext) {
        guard mark.line >= f.top, mark.line <= f.top + UInt64(f.rows.count) else { return }
        let y = Int(mark.line - f.top), m = metrics, color = palette.theme.cursor.cg
        func blank(_ y: Int) -> Bool { f.rows.indices.contains(y) && f.rows[y]?.isBlank == true }
        let row = blank(y) ? y : blank(y - 1) ? y - 1 : nil
        guard let at = row.map({ rowY($0).map { $0 + m.cellH / 2 } }) ?? (y == 0 ? padY : rowY(y - 1).map { $0 + m.cellH }) else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: mark.words, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts.regular,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil), end = bounds.width - padX
        let x = row == nil ? max(end - w - 3 * m.cellW, padX) : padX + 3 * m.cellW
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: padX, y: at.rounded() - 0.5, width: end - padX, height: 1))
        ctx.setFillColor(palette.theme.bg.cg)
        ctx.fill(CGRect(x: x - m.cellW, y: at - m.cellH / 2, width: w + 2 * m.cellW, height: m.cellH))
        ctx.saveGState()
        ctx.textPosition = CGPoint(x: x, y: at - m.cellH / 2 + ((m.cellH - (m.ascent + m.descent)) / 2 + m.ascent).rounded())
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func drawCursor(_ f: Screen, baseline: CGFloat, in ctx: CGContext) {
        let c = f.cursor
        let row = f.live - f.top + UInt64(c.row)
        let active = focused && window?.isKeyWindow == true
        guard c.visible, f.modes.cursorShown, cursorOn || !active, row < UInt64(f.rows.count), let y = rowY(Int(row)) else { return }
        let m = metrics
        let at = CGPoint(x: padX + CGFloat(c.col) * m.cellW, y: y)
        let cell = CGRect(origin: at, size: CGSize(width: m.cellW, height: m.cellH))
        ctx.setFillColor(palette.theme.cursor.cg)
        if !marked.isEmpty {
            drawMarked(at: at, baseline: baseline, in: ctx)
            return
        }
        switch (active, c.shape) {
        case (false, _), (true, 3):
            ctx.setStrokeColor(palette.theme.cursor.cg)
            ctx.setLineWidth(1)
            ctx.stroke(cell.insetBy(dx: 0.5, dy: 0.5))
        case (true, 0):
            ctx.fill(CGRect(x: at.x, y: at.y, width: 2, height: m.cellH))
        case (true, 2):
            ctx.fill(CGRect(x: at.x, y: at.y + m.cellH - 2, width: m.cellW, height: 2))
        default:
            ctx.setFillColor(palette.theme.cursor.cg.copy(alpha: 0.85) ?? palette.theme.cursor.cg)
            ctx.fill(cell)
            if let r = f.rows[Int(row)], let d = cache[r.generation] {
                draw(d.runs, at: CGPoint(x: padX, y: at.y + baseline), in: ctx, only: Int(c.col), color: palette.theme.cursorText.cg)
            }
        }
    }

    private func drawMarked(at: CGPoint, baseline: CGFloat, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts.regular,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): palette.theme.fg.cg,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: marked, attributes: attrs))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.setFillColor(palette.theme.bg.cg)
        ctx.fill(CGRect(x: at.x, y: at.y, width: w, height: metrics.cellH))
        ctx.saveGState()
        ctx.textPosition = CGPoint(x: at.x, y: at.y + baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        ctx.setFillColor(palette.theme.cursor.cg)
        ctx.fill(CGRect(x: at.x, y: at.y + metrics.cellH - 1.5, width: w, height: 1.5))
    }

    private func ink(for st: Style) -> Ink {
        let theme = palette.theme
        var fg = palette.resolve(st.fg, default: theme.fg)
        var bg = palette.resolve(st.bg, default: theme.bg)
        if st.inverse { swap(&fg, &bg) }
        if st.faint { fg = blend(fg, 0.5, over: bg) }
        if st.invisible { fg = bg }
        let color = fg.cg
        var decos: [(kind: UInt8, color: CGColor)] = []
        if (1..<6).contains(st.underline) { decos.append((st.underline, palette.resolve(st.underlineColor, default: fg).cg)) }
        if st.strikethrough { decos.append((strike, color)) }
        return Ink(text: [NSAttributedString.Key(kCTFontAttributeName as String): fonts.font(bold: st.bold, italic: st.italic),
                          NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                          NSAttributedString.Key(kCTLigatureAttributeName as String): 0],
                   bg: (st.inverse || st.bg != .default) && bg != theme.bg ? bg.cg : nil, decos: decos)
    }

    /// Shapes a row: CoreText picks glyphs and fallback fonts, then every glyph moves to its cell's column.
    private func build(_ row: ReplicaRow, cols: Int, styles: [UInt16: Style], inks: inout [UInt16: Ink]) -> RowDrawing {
        let cw = metrics.cellW
        var d = RowDrawing()
        let cells = row.cells
        let last = (cells.lastIndex { ($0.codepoint != 0 && $0.codepoint != 32) || $0.style != 0 } ?? -1) + 1
        var chars = String.UnicodeScalarView()
        var parts: [(start: Int, ink: Ink)] = []
        var style: UInt16?
        var ink = Ink(text: [:], bg: nil, decos: [])
        var colAt: [Int] = []
        var startAt: [Int] = []
        for x in 0..<min(last, cols) {
            let cell = cells[x]
            if cell.isSpacer { continue }
            let start = colAt.count
            if cell.style != style {
                style = cell.style
                ink = inks[cell.style] ?? self.ink(for: styles[cell.style] ?? Style())
                inks[cell.style] = ink
                parts.append((start, ink))
            }
            let x0 = CGFloat(x) * cw, x1 = CGFloat(x + (cell.isWide ? 2 : 1)) * cw
            if let c = ink.bg {
                if let l = d.bgs.last, abs(l.x + l.w - x0) < 0.01, l.color == c {
                    d.bgs[d.bgs.count - 1].w += x1 - x0
                } else {
                    d.bgs.append((x0, x1 - x0, c))
                }
            }
            for (kind, color) in ink.decos {
                if let i = d.decos.lastIndex(where: { $0.kind == kind }), abs(d.decos[i].x1 - x0) < 0.01, d.decos[i].color == color {
                    d.decos[i].x1 = x1
                } else {
                    d.decos.append(Deco(x0: x0, x1: x1, kind: kind, color: color))
                }
            }
            chars.append(cell.codepoint == 0 ? " " : Unicode.Scalar(cell.codepoint) ?? " ")
            var units = UTF16.width(chars.last!)
            for e in cell.extra {
                guard let u = Unicode.Scalar(e) else { continue }
                chars.append(u)
                units += UTF16.width(u)
            }
            for _ in 0..<units {
                colAt.append(x)
                startAt.append(start)
            }
        }
        let text = NSMutableAttributedString(string: String(chars))
        for (i, p) in parts.enumerated() {
            let end = i + 1 < parts.count ? parts[i + 1].start : text.length
            text.setAttributes(p.ink.text, range: NSRange(location: p.start, length: end - p.start))
        }
        guard text.length > 0 else { return d }
        let line = CTLineCreateWithAttributedString(text)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var firstX = [CGFloat?](repeating: nil, count: text.length)
        var shaped: [(CTRun, [CGGlyph], [CGPoint], [CFIndex])] = []
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n)
            var pos = [CGPoint](repeating: .zero, count: n)
            var idx = [CFIndex](repeating: 0, count: n)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &pos)
            CTRunGetStringIndices(run, CFRange(), &idx)
            for i in 0..<n where idx[i] < startAt.count {
                let s = startAt[idx[i]]
                if firstX[s] == nil { firstX[s] = pos[i].x }
            }
            shaped.append((run, glyphs, pos, idx))
        }
        for (run, glyphs, pos, idx) in shaped {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let font = attrs[kCTFontAttributeName] as! CTFont
            let color = attrs[kCTForegroundColorAttributeName].map { $0 as! CGColor } ?? palette.theme.fg.cg
            var g = GlyphRun(font: font, color: color, glyphs: [], positions: [], cols: [])
            for i in glyphs.indices where idx[i] < colAt.count {
                let col = colAt[idx[i]]
                let dx = pos[i].x - (firstX[startAt[idx[i]]] ?? pos[i].x)
                g.glyphs.append(glyphs[i])
                g.positions.append(CGPoint(x: CGFloat(col) * cw + dx, y: pos[i].y))
                g.cols.append(col)
            }
            d.runs.append(g)
        }
        return d
    }

    // MARK: a prompt's images

    /// Finds the images on screen and where they and the rows stand; answers the height of the room below each row that has some.
    private func makeRoom(_ f: Screen) -> [Int: CGFloat] {
        shown = []
        let live = f.top == f.live
        var found: [(row: ImageRow, pictures: [(ImageLabel, PromptImage)], frames: [CGRect])] = []
        if let pane, let cli = pane.info?.cli {
            let most = CGFloat(min(6, max(2, f.rows.count / 4))) * metrics.cellH - 2 * imagePad
            let rows = imageRows(f.rows, styles: f.styles, cli: cli, live: live)
            pane.pictures.show(rows.flatMap(\.labels))
            for row in rows {
                let ready = row.labels.compactMap { l in pane.pictures[l].map { (l, $0) } }
                guard !ready.isEmpty else { continue }
                let x = CGFloat(row.col) * metrics.cellW
                found.append((row, ready, strip(ready.map(\.1.size), width: CGFloat(f.cols) * metrics.cellW - x, height: most)))
            }
        }
        func height(_ frames: [CGRect]) -> Int { Int((((frames.map(\.height).max() ?? 0) + 2 * imagePad) / metrics.cellH).rounded(.up)) }
        let cursor = live ? Int(f.cursor.row) : -1
        spread = Spread(blank: f.rows.enumerated().map { $0 != cursor && $1?.isBlank == true }, gaps: found.map { Gap(after: $0.row.row, rows: height($0.frames)) },
                        above: live ? nil : Int(f.top - f.base), up: lifted)
        lifted = min(lifted, spread.hidden)
        var room: [Int: CGFloat] = [:]
        for (row, pictures, frames) in found {
            room[row.row] = CGFloat(height(frames)) * metrics.cellH
            guard let y = rowY(row.row) else { continue }
            for ((label, picture), frame) in zip(pictures, frames) {
                shown.append(Shown(label: label, picture: picture, frame: frame.offsetBy(dx: padX + CGFloat(row.col) * metrics.cellW, dy: y + metrics.cellH + imagePad)))
            }
        }
        return room
    }

    /// The top of row `y` of the view; nil for one that gave its room to an image.
    private func rowY(_ y: Int) -> CGFloat? {
        guard spread.places.indices.contains(y) else { return padY + CGFloat(y) * metrics.cellH }
        return spread.places[y].map { padY + CGFloat($0) * metrics.cellH }
    }

    private func draw(_ s: Shown, in ctx: CGContext) {
        let r = s.frame, path = CGPath(roundedRect: r, cornerWidth: min(4, r.width / 2), cornerHeight: min(4, r.height / 2), transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(s.picture.image, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
        let hover = s.label == hoverImage
        ctx.setStrokeColor(hover ? palette.theme.cursor.cg : palette.theme.fg.cg.copy(alpha: 0.25) ?? palette.theme.fg.cg)
        ctx.setLineWidth(hover ? 2 : 1)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private func image(at p: NSPoint) -> Shown? { shown.first { $0.frame.contains(p) } }

    private func grow(_ s: Shown) {
        zoom?.removeFromSuperview()
        let z = ZoomView(picture: s.picture, number: s.label.number, from: s.frame, in: bounds, ground: palette.theme.bg.cg)
        z.onClose = { [weak self] in self?.shrink() }
        addSubview(z)
        zoom = z
        z.open()
    }

    private func shrink() {
        guard let z = zoom else { return }
        zoom = nil
        z.close(to: shown.first { $0.picture.path == z.path }?.frame)
    }

    // MARK: scrollback

    private func scrollState() -> (live: UInt64, base: UInt64, rows: UInt64, modes: Modes) {
        conn.withReplica { ($0.firstLiveLine, $0.scrollbackBase, UInt64($0.rows), $0.modes) }
    }

    /// Lines the view is scrolled back from the live screen; nil when it follows it.
    var scrolledBy: UInt64? {
        guard let top = viewTop else { return nil }
        let live = scrollState().live
        return live > top ? live - top : nil
    }

    func scrollToLive() {
        guard viewTop != nil else { return }
        viewTop = nil
        needsDisplay = true
        pane?.scrolled()
    }

    /// Whether the view stands at the mark.
    var atMark: Bool { mark != nil && viewTop != nil && viewTop == markTop }

    private var markTop: UInt64? {
        let s = scrollState()
        return mark.map { max($0.line > 2 ? $0.line - 2 : 0, s.base) }.flatMap { $0 < s.live ? $0 : nil }
    }

    /// To the mark, a little below the view's top, and from there back to the live screen.
    func toggleMark() {
        viewTop = atMark ? nil : markTop
        needsDisplay = true
        pane?.scrolled()
    }

    func show(_ match: Selection) {
        selection = match
        let s = scrollState()
        viewTop = match.anchor.line >= s.live ? nil : max(match.anchor.line > s.rows / 2 ? match.anchor.line - s.rows / 2 : 0, s.base)
        needsDisplay = true
        pane?.scrolled()
    }

    override func scrollWheel(with e: NSEvent) {
        let lines = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / metrics.cellH : e.scrollingDeltaY * 3
        scrollAccum += lines
        let steps = Int(scrollAccum.rounded(.towardZero))
        scrollAccum -= CGFloat(steps)
        guard steps != 0 else { return }
        let s = scrollState()
        let n = min(abs(steps), 10)
        if viewTop == nil, s.modes.mouseReporting || s.modes.altScreen || s.live == s.base {
            let to = min(max(lifted + steps, 0), spread.hidden)
            if to != lifted {
                lifted = to
                needsDisplay = true
                return
            }
        }
        if s.modes.mouseReporting {
            let (col, row, x, y) = pointer(convert(e.locationInWindow, from: nil))
            let ev = MouseEvent(action: 0, button: steps > 0 ? 4 : 5, mods: Keys.mods(e.modifierFlags), col: col, row: row, x: x, y: y)
            for _ in 0..<n { conn.send(.mouse(ev)) }
        } else if s.modes.altScreen {
            for _ in 0..<n { conn.send(.key(steps > 0 ? Keys.arrowUp : Keys.arrowDown)) }
        } else {
            let cur = Int64(viewTop ?? s.live)
            let t = UInt64(min(max(cur - Int64(steps), Int64(s.base)), Int64(s.live)))
            viewTop = t < s.live ? t : nil
            needsDisplay = true
            pane?.scrolled()
        }
    }

    // MARK: the mouse

    private func pointer(_ p: NSPoint) -> (UInt16, UInt16, Float, Float) {
        let (cols, rows) = conn.withReplica { (Int($0.cols), Int($0.rows)) }
        let col = min(max(Int(((p.x - padX) / metrics.cellW).rounded(.down)), 0), max(cols - 1, 0))
        let row = min(max(spread.row(at: Int(((p.y - padY) / metrics.cellH).rounded(.down))), 0), max(rows - 1, 0))
        let w = Float(metrics.cellW.rounded()), h = Float(metrics.cellH.rounded())
        return (UInt16(col), UInt16(row), (Float(col) + 0.5) * w, (Float(row) + 0.5) * h)
    }

    private func absPos(_ p: NSPoint) -> Pos {
        let (col, row, _, _) = pointer(p)
        let s = scrollState()
        let top = min(max(viewTop ?? s.live, s.base), s.live)
        return Pos(top + UInt64(row), col)
    }

    private func link(at p: NSPoint) -> (url: String, segments: [Segment])? {
        let pos = absPos(p)
        return conn.withReplica { linkAt($0, pos) }
    }

    private func report(_ action: UInt8, button: UInt8, _ e: NSEvent) {
        guard scrollState().modes.mouseReporting else { return }
        let (col, row, x, y) = pointer(convert(e.locationInWindow, from: nil))
        if action == 2, let c = mouseCell, c == (col, row) { return }
        mouseCell = (col, row)
        conn.send(.mouse(MouseEvent(action: action, button: button, mods: Keys.mods(e.modifierFlags), col: col, row: row, x: x, y: y)))
    }

    override func mouseDown(with e: NSEvent) {
        pane?.clicked()
        let p = convert(e.locationInWindow, from: nil)
        if e.modifierFlags.contains(.command), let l = link(at: p) {
            linkPress = l.url
            return
        }
        if let i = image(at: p) {
            imagePress = i.label
            return
        }
        if scrollState().modes.mouseReporting && !e.modifierFlags.contains(.shift) {
            report(0, button: 1, e)
            return
        }
        let pos = absPos(p)
        switch e.clickCount {
        case 2: selection = conn.withReplica { wordAt($0, pos) }
        case 3...:
            let cols = conn.withReplica { $0.cols }
            selection = Selection(anchor: Pos(pos.line, 0), head: Pos(pos.line, cols > 0 ? cols - 1 : 0))
        default:
            if let s = selection, e.modifierFlags.contains(.shift) {
                selection = Selection(anchor: s.anchor, head: pos)
            } else {
                selection = .at(pos)
            }
        }
        selecting = true
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let url = linkPress {
            linkPress = nil
            if link(at: p)?.url == url { Self.open(url) }
            return
        }
        if let label = imagePress {
            imagePress = nil
            if let i = image(at: p), i.label == label { grow(i) }
            return
        }
        if selecting {
            selecting = false
            if e.clickCount <= 1, !e.modifierFlags.contains(.shift), let s = selection, s.anchor == s.head { selection = nil }
            needsDisplay = true
            return
        }
        report(1, button: 1, e)
    }

    override func mouseDragged(with e: NSEvent) {
        if imagePress != nil { return }
        if selecting {
            let pos = absPos(convert(e.locationInWindow, from: nil))
            if let s = selection, s.head != pos {
                selection = Selection(anchor: s.anchor, head: pos)
                needsDisplay = true
            }
            return
        }
        report(2, button: 1, e)
    }

    override func mouseMoved(with e: NSEvent) {
        updateHover(e)
        if hoverImage == nil { report(2, button: 0, e) }
    }

    override func flagsChanged(with e: NSEvent) {
        updateHover(e)
        super.flagsChanged(with: e)
    }

    private func updateHover(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let hover = e.modifierFlags.contains(.command) && bounds.contains(p) ? link(at: p)?.segments : nil
        let over = zoom == nil ? image(at: p)?.label : nil
        if hover != hoverLink || over != hoverImage {
            hoverLink = hover
            hoverImage = over
            needsDisplay = true
            pointerShape.set()
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        pane?.clicked()
        if scrollState().modes.mouseReporting { return report(0, button: 2, e) }
        super.rightMouseDown(with: e)
    }

    override func rightMouseUp(with e: NSEvent) { report(1, button: 2, e) }

    override func otherMouseDown(with e: NSEvent) {
        pane?.clicked()
        if e.buttonNumber == 2 { report(0, button: 3, e) }
    }

    override func otherMouseUp(with e: NSEvent) {
        if e.buttonNumber == 2 { report(1, button: 3, e) }
    }

    private var pointerShape: NSCursor { hoverLink == nil && hoverImage == nil ? .iBeam : .pointingHand }

    override func updateTrackingAreas() {
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with e: NSEvent) {
        pointerShape.set()
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Find…", action: #selector(AppDelegate.find(_:)), keyEquivalent: "")
        return m
    }

    static func open(_ url: String) {
        guard url.hasPrefix("https://") || url.hasPrefix("http://"), let u = URL(string: url) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: the keyboard

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, !e.modifierFlags.contains(.command) else { return false }
        keyDown(with: e)
        return true
    }

    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command) { return }
        if zoom != nil {
            shrink()
            if e.keyCode == 53 { return }
        }
        let wasMarked = !marked.isEmpty
        keyText = []
        interpretKeyEvents([e])
        let text = keyText?.joined() ?? ""
        keyText = nil
        if !marked.isEmpty || (wasMarked && text.isEmpty) {
            needsDisplay = true
            return
        }
        let ev = wasMarked ? KeyEvent(key: 0, text: text) : Keys.event(e, text: text)
        guard let ev else { return }
        if viewTop != nil || selection != nil || lifted > 0 {
            viewTop = nil
            lifted = 0
            selection = nil
            needsDisplay = true
            pane?.scrolled()
        }
        conn.send(.key(ev))
        pane?.typed()
    }

    override func doCommand(by selector: Selector) {}

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = ""
        if keyText != nil {
            keyText?.append(s)
        } else if !s.isEmpty {
            conn.send(.key(KeyEvent(key: 0, text: s)))
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        needsDisplay = true
    }

    func unmarkText() {
        marked = ""
        needsDisplay = true
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let c = conn.withReplica { $0.cursor }
        let r = NSRect(x: padX + CGFloat(c.col) * metrics.cellW, y: rowY(Int(c.row)) ?? padY, width: metrics.cellW, height: metrics.cellH)
        guard let w = window else { return .zero }
        return w.convertToScreen(convert(r, to: nil))
    }

    // MARK: the pasteboard

    @objc func copy(_ sender: Any?) {
        guard let sel = selection else { return }
        let text = conn.withReplica { copyText($0, sel) }
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        var text = pb.string(forType: .string)
        if text == nil {
            for (type, uti) in [(NSPasteboard.PasteboardType.png, "public.png"), (.tiff, "public.tiff")] {
                if let data = pb.data(forType: type), let url = Drops.savePastedImage(data: data, uti: uti, paneId: conn.paneId) {
                    text = Drops.typed(paths: [url])
                    break
                }
            }
        }
        guard let text else { return }
        typePaste(text)
    }

    private func typePaste(_ text: String) {
        viewTop = nil
        lifted = 0
        needsDisplay = true
        pane?.scrolled()
        conn.send(.paste(allowUnsafe: false, text: text))
        pane?.typed()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? selection != nil : true
    }

    // MARK: dropped files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        let kept = urls.map { Drops.keepDropped(path: $0, paneId: conn.paneId) }
        pane?.clicked()
        typePaste(Drops.typed(paths: kept))
        return true
    }
}
