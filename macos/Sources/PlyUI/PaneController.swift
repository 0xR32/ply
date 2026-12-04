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
    @Published var position = 0
    @Published private(set) var focused = false
    @Published private(set) var title = ""
    @Published private(set) var exitCode: Int32?
    @Published private(set) var scrolledBy: UInt64?
    @Published var findOpen = false
    @Published private(set) var findCount = ""
    @Published private(set) var findFocus = 0
    private(set) var findQuery = ""
    private var matches: [Selection] = []
    private var current: Int?
    private var findVersion: [UInt64] = []

    nonisolated var id: PaneID { paneId }

    init(paneId: PaneID, model: AppModel) {
        self.paneId = paneId
        self.model = model
        conn = DataConnection(paneId: paneId)
        term = TerminalView(pane: self, conn: conn, metrics: model.metrics, fonts: model.termFonts, palette: model.palette)
        conn.onWake = { [weak self] in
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
        conn.close()
    }

    func setFocused(_ f: Bool) {
        focused = f
        term.focused = f
        conn.setFocus(f)
        if f, !findOpen { takeKeyboard() }
    }

    func takeKeyboard() {
        guard let w = term.window, w.firstResponder !== term, model?.sheet == nil else { return }
        w.makeFirstResponder(term)
    }

    func restyle() {
        guard let m = model else { return }
        term.restyle(metrics: m.metrics, fonts: m.termFonts, palette: m.palette)
    }

    func clicked() {
        guard let m = model else { return }
        if m.controllers.indices.contains(position), m.focused != position { m.setFocus(position) }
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
        scrolled()
        term.needsDisplay = true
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
