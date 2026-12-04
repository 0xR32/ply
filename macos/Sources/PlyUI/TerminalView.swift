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

private struct Screen {
    let top: UInt64
    let live: UInt64
    let cols: Int
    let rows: [ReplicaRow?]
    let styles: [UInt16: Style]
    let cursor: Cursor
    let modes: Modes
}

private let strike: UInt8 = 9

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
    private var scrollAccum: CGFloat = 0
    private var cursorOn = true
    private var keyText: [String]?
    private var marked = ""
    private var blink: Timer?
    var focused = false {
        didSet { if focused != oldValue { cursorOn = true; needsDisplay = true } }
    }

    init(pane: PaneController, conn: DataConnection, metrics: Metrics, fonts: TermFonts, palette: PlyKit.Palette) {
        self.pane = pane
        self.conn = conn
        self.metrics = metrics
        self.fonts = fonts
        self.palette = palette
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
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
    override var acceptsFirstResponder: Bool { true }

    private var padX: CGFloat { (metrics.cellW * 1.2).rounded() }
    private var padY: CGFloat { (metrics.cellH * 0.4).rounded() }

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

    private func sendGrid() {
        guard bounds.width > metrics.cellW * 4, bounds.height > metrics.cellH * 2 else { return }
        let cols = max(1, Int(((bounds.width - 2 * padX) / metrics.cellW).rounded(.down)))
        let rows = max(1, Int(((bounds.height - 2 * padY) / metrics.cellH).rounded(.down)))
        conn.ensureGrid(Geometry(cols: UInt16(min(cols, 1000)), rows: UInt16(min(rows, 500)),
                                 cellWidth: UInt16(metrics.cellW.rounded()), cellHeight: UInt16(metrics.cellH.rounded())))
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
            return Screen(top: t, live: live, cols: Int(r.cols), rows: (0..<UInt64(r.rows)).map { r.row(atLine: t + $0) },
                         styles: r.styles, cursor: r.cursor, modes: r.modes)
        }
        guard let f = frame else { return }
        let m = metrics
        let baseline = ((m.cellH - (m.ascent + m.descent)) / 2 + m.ascent).rounded()
        let sel = selection?.ordered
        var missing: UInt64?
        var next: [UInt64: RowDrawing] = [:]
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (y, row) in f.rows.enumerated() {
            let line = f.top + UInt64(y)
            guard let row else {
                if line < f.live, missing == nil { missing = line }
                continue
            }
            let d = cache[row.generation] ?? build(row, cols: f.cols, styles: f.styles)
            next[row.generation] = d
            let ry = padY + CGFloat(y) * m.cellH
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
        cache = next
        if let segs = hoverLink {
            ctx.setFillColor(theme.cursor.cg)
            for s in segs where s.line >= f.top && s.line < f.top + UInt64(f.rows.count) && s.last >= s.first {
                let y = padY + CGFloat(s.line - f.top + 1) * m.cellH - 1.5
                ctx.fill(CGRect(x: padX + CGFloat(s.first) * m.cellW, y: y, width: CGFloat(s.last - s.first + 1) * m.cellW, height: 1.5))
            }
        }
        drawCursor(f, baseline: baseline, in: ctx)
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

    private func drawCursor(_ f: Screen, baseline: CGFloat, in ctx: CGContext) {
        let c = f.cursor
        let row = f.live - f.top + UInt64(c.row)
        let active = focused && window?.isKeyWindow == true
        guard c.visible, f.modes.cursorShown, cursorOn || !active, row < UInt64(f.rows.count) else { return }
        let m = metrics
        let at = CGPoint(x: padX + CGFloat(c.col) * m.cellW, y: padY + CGFloat(row) * m.cellH)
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

    /// Shapes a row: CoreText picks glyphs and fallback fonts, then every glyph moves to its cell's column.
    private func build(_ row: ReplicaRow, cols: Int, styles: [UInt16: Style]) -> RowDrawing {
        let theme = palette.theme
        let cw = metrics.cellW
        var d = RowDrawing()
        let cells = row.cells
        let last = (cells.lastIndex { ($0.codepoint != 0 && $0.codepoint != 32) || $0.style != 0 } ?? -1) + 1
        let text = NSMutableAttributedString()
        var colAt: [Int] = []
        var startAt: [Int] = []
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let ligKey = NSAttributedString.Key(kCTLigatureAttributeName as String)
        for x in 0..<min(last, cols) {
            let cell = cells[x]
            if cell.isSpacer { continue }
            let st = cell.style == 0 ? Style() : styles[cell.style] ?? Style()
            var fg = palette.resolve(st.fg, default: theme.fg)
            var bg = palette.resolve(st.bg, default: theme.bg)
            var bgSet = st.bg != .default
            if st.inverse {
                swap(&fg, &bg)
                bgSet = true
            }
            if st.faint { fg = blend(fg, 0.5, over: bg) }
            if st.invisible { fg = bg }
            let width = cell.isWide ? 2 : 1
            let x0 = CGFloat(x) * cw, x1 = CGFloat(x + width) * cw
            if bgSet && bg != theme.bg {
                let c = bg.cg
                if let l = d.bgs.last, abs(l.x + l.w - x0) < 0.01, l.color == c {
                    d.bgs[d.bgs.count - 1].w += x1 - x0
                } else {
                    d.bgs.append((x0, x1 - x0, c))
                }
            }
            let fgc = fg.cg
            for (kind, color) in [(st.underline, palette.resolve(st.underlineColor, default: fg).cg), (st.strikethrough ? strike : 0, fgc)] where kind != 0 && kind < 6 || kind == strike {
                if let i = d.decos.lastIndex(where: { $0.kind == kind }), abs(d.decos[i].x1 - x0) < 0.01, d.decos[i].color == color {
                    d.decos[i].x1 = x1
                } else {
                    d.decos.append(Deco(x0: x0, x1: x1, kind: kind, color: color))
                }
            }
            var s = String.UnicodeScalarView()
            s.append(cell.codepoint == 0 ? " " : Unicode.Scalar(cell.codepoint) ?? " ")
            for e in cell.extra { if let u = Unicode.Scalar(e) { s.append(u) } }
            let str = String(s)
            let start = text.length
            text.append(NSAttributedString(string: str, attributes: [fontKey: fonts.font(bold: st.bold, italic: st.italic), colorKey: fgc, ligKey: 0]))
            for _ in 0..<(text.length - start) {
                colAt.append(x)
                startAt.append(start)
            }
        }
        guard text.length > 0 else { return d }
        let line = CTLineCreateWithAttributedString(text)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var firstX: [Int: CGFloat] = [:]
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
            let color = attrs[kCTForegroundColorAttributeName].map { $0 as! CGColor } ?? theme.fg.cg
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
        let row = min(max(Int(((p.y - padY) / metrics.cellH).rounded(.down)), 0), max(rows - 1, 0))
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
        if selecting {
            selecting = false
            if e.clickCount <= 1, !e.modifierFlags.contains(.shift), let s = selection, s.anchor == s.head { selection = nil }
            needsDisplay = true
            return
        }
        report(1, button: 1, e)
    }

    override func mouseDragged(with e: NSEvent) {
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
        report(2, button: 0, e)
    }

    override func flagsChanged(with e: NSEvent) {
        updateHover(e)
        super.flagsChanged(with: e)
    }

    private func updateHover(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let hover = e.modifierFlags.contains(.command) && bounds.contains(p) ? link(at: p)?.segments : nil
        if hover != hoverLink {
            hoverLink = hover
            needsDisplay = true
            (hover == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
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

    override func updateTrackingAreas() {
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with e: NSEvent) {
        (hoverLink == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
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
        if viewTop != nil || selection != nil {
            viewTop = nil
            selection = nil
            needsDisplay = true
            pane?.scrolled()
        }
        conn.send(.key(ev))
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
        let r = NSRect(x: padX + CGFloat(c.col) * metrics.cellW, y: padY + CGFloat(c.row) * metrics.cellH, width: metrics.cellW, height: metrics.cellH)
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
        needsDisplay = true
        pane?.scrolled()
        conn.send(.paste(allowUnsafe: false, text: text))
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
