import AppKit
import PlyKit

/// One pane on screen: its C2 connection, its terminal view, and what its header and find bar show.
@MainActor
final class PaneController: ObservableObject, Identifiable {
    let paneId: PaneID
    private weak var model: AppModel?
    let conn: DataConnection
    private(set) var term: TerminalView!
    @Published var info: Pane?
    let pictures: Pictures
    @Published var position = 0
    @Published private(set) var focused = false
    @Published private(set) var title = ""
    @Published private(set) var exitCode: Int32?
    @Published private(set) var scrolledBy: UInt64?
    /// Lines that came while the user was elsewhere, until they type here.
    @Published private(set) var fresh: UInt64?
    private var left: Mark?
    @Published var findOpen = false
    @Published private(set) var findCount = ""
    @Published private(set) var findFocus = 0
    private(set) var findQuery = ""
    private var matches: [Selection] = []
    private var current: Int?
    private var findVersion: [UInt64] = []

    nonisolated var id: PaneID { paneId }

    /// Takes over `conn` when the pane was already read off screen, so that it shows at once.
    init(paneId: PaneID, model: AppModel, conn: DataConnection?) {
        self.paneId = paneId
        self.model = model
        self.conn = conn ?? DataConnection(paneId: paneId)
        pictures = model.pictures(of: paneId)
        term = TerminalView(pane: self, conn: self.conn, metrics: model.metrics, fonts: model.termFonts, palette: model.palette)
        pictures.onChange = { [weak self] in self?.term.needsDisplay = true }
        self.conn.onWake = { [weak self] in
            MainActor.assumeIsolated { self?.wake() }
        }
    }

    /// The pane's status with a seen EXIT applied before plyd's own `pane.status` arrives.
    var shown: Pane? {
        guard var p = info else { return nil }
        if let code = exitCode, p.exitCode == nil {
            p.status = .exited
            p.exitCode = code
        }
        return p
    }

    var displayTitle: String {
        if let t = info?.title, !t.isEmpty { return t }
        return title.isEmpty ? "pane \(paneId)" : title
    }

    func detach() {
        term.stop()
        term.removeFromSuperview()
        pictures.show([])
        conn.close()
    }

    func setFocused(_ f: Bool) {
        focused = f
        term.focused = f
        conn.setFocus(f)
        if f, !findOpen { takeKeyboard() }
    }

    func takeKeyboard() {
        guard focused, let w = term.window, w.firstResponder !== term, model?.covered == false else { return }
        w.makeFirstResponder(term)
    }

    func restyle() {
        guard let m = model else { return }
        term.restyle(metrics: m.metrics, fonts: m.termFonts, palette: m.palette)
    }

    func clicked() {
        guard let m = model else { return }
        if m.controllers.indices.contains(position), m.focused != position { m.focusPane(paneId) }
        if !findOpen || term.window?.firstResponder !== term { term.window?.makeFirstResponder(term) }
    }

    func scrolled() {
        let s = term.scrolledBy
        if s != scrolledBy { scrolledBy = s }
    }

    private func wake() {
        conn.consumeWake()
        let t = conn.title
        if t != title { title = t }
        let e = conn.exitCode
        if e != exitCode { exitCode = e }
        if findOpen {
            _ = conn.fetchAll()
            refreshFind(queryChanged: false)
        }
        compare()
        scrolled()
        term.needsDisplay = true
        model?.woke(paneId)
    }

    // MARK: where the user stopped reading

    func stoppedReading() {
        left = nil
        fresh = nil
        term.mark = nil
        model?.marks[paneId] = conn.withReplica { Mark($0, at: Date()) }
    }

    func startedReading() {
        left = model?.marks.removeValue(forKey: paneId)
        compare()
    }

    /// Finds where new output begins once the lines to compare are here; the count stays as it was on arrival.
    private func compare() {
        guard let l = left else { return }
        switch conn.withReplica(l.compared) {
        case .waiting: return
        case .missing(let line): conn.fetchHistory(around: line)
        case .same: left = nil
        case let .fresh(line, count):
            left = nil
            fresh = count
            let ago = age(seconds: Int(Date().timeIntervalSince(l.at)))
            term.mark = (line, "you left here \(ago == "now" ? "just now" : ago + " ago")")
        }
    }

    func typed() {
        guard fresh != nil else { return }
        fresh = nil
        term.mark = nil
    }

    // MARK: find

    func openFind() {
        findOpen = true
        findFocus += 1
        refreshFind(queryChanged: false)
    }

    func closeFind() {
        findOpen = false
        findQuery = ""
        matches = []
        current = nil
        findCount = ""
        term.window?.makeFirstResponder(term)
    }

    func setQuery(_ q: String) {
        guard q != findQuery else { return }
        findQuery = q
        refreshFind(queryChanged: true)
    }

    /// Searches again when the query changed or lines or scrollback pages arrived; a new query starts at the newest match.
    private func refreshFind(queryChanged: Bool) {
        let query = findQuery
        let (version, found) = conn.withReplica { r -> ([UInt64], [Selection]) in
            let v = [r.lastSeq ?? 0, UInt64(r.history.count), r.scrollbackBase]
            if !queryChanged && v == findVersion { return (v, matches) }
            return (v, find(r, query, from: r.scrollbackBase, to: r.firstLiveLine + UInt64(r.rows)))
        }
        findVersion = version
        matches = found
        if let c = current, !queryChanged, !found.isEmpty {
            current = min(c, found.count - 1)
        } else {
            current = found.isEmpty ? nil : found.count - 1
        }
        findCount = query.isEmpty ? "" : found.isEmpty ? "No matches" : "\((current ?? 0) + 1) of \(found.count)"
        if queryChanged { showMatch() }
    }

    func stepMatch(older: Bool) {
        guard let c = current, !matches.isEmpty else { return }
        current = older ? max(c - 1, 0) : min(c + 1, matches.count - 1)
        findCount = "\((current ?? 0) + 1) of \(matches.count)"
        showMatch()
    }

    private func showMatch() {
        guard let c = current, matches.indices.contains(c) else { return }
        term.show(matches[c])
    }
}
