/// The panes ⌘J goes to: those that need the user, the longest wait first, then those that finished unseen.
public func waitingOrder(_ panes: [Pane], unread: Set<PaneID>, since: [PaneID: UInt64]) -> [PaneID] {
    func longestFirst(_ ps: [Pane]) -> [PaneID] {
        let at = ps.map { since[$0.id] ?? $0.lastActivityAt ?? $0.createdAt }
        return ps.indices.sorted { (at[$0], $0) < (at[$1], $1) }.map { ps[$0].id }
    }
    return longestFirst(panes.filter(\.needsYou)) + longestFirst(panes.filter { !$0.needsYou && unread.contains($0.id) })
}

/// One round of ⌘J: every pane that waits is visited once, then the pane it began in.
public struct Round: Equatable, Sendable {
    /// Where the round began and ends; nil between rounds.
    public private(set) var home: PaneID?
    /// How often each visited pane had asked by then, so that a new question counts again.
    private var visited: [PaneID: Int] = [:]

    public init() {}

    /// The panes of `order` this round has still to visit.
    public func left(_ order: [PaneID], here: PaneID?, asked: [PaneID: Int]) -> [PaneID] {
        order.filter { $0 != here && visited[$0] != asked[$0, default: 0] }
    }

    /// The next pane to go to; nil when nothing waits and the round is already home.
    public mutating func next(_ order: [PaneID], here: PaneID?, asked: [PaneID: Int]) -> PaneID? {
        if let id = left(order, here: here, asked: asked).first {
            visit(id, here: here, asked: asked)
            return id
        }
        let back = home == here ? nil : home, ended = !visited.isEmpty
        leave()
        return back ?? (ended ? next(order, here: here, asked: asked) : nil)
    }

    /// Notes a visit, which begins a round when there is none.
    public mutating func visit(_ id: PaneID, here: PaneID?, asked: [PaneID: Int]) {
        home = home ?? here
        visited[id] = asked[id, default: 0]
    }

    /// Ends the round, as going somewhere by hand does.
    public mutating func leave() {
        home = nil
        visited = [:]
    }

    /// The pane is gone, so the round cannot end there.
    public mutating func forget(_ id: PaneID) {
        if home == id { home = nil }
    }
}

/// How long ago, in the largest whole unit: "now", "4 min", "2 h", "3 d".
public func age(seconds s: Int) -> String {
    s < 60 ? "now" : s < 3600 ? "\(s / 60) min" : s < 86_400 ? "\(s / 3600) h" : "\(s / 86_400) d"
}

/// A tab's panes with a closed one back at `index`, or at the end when the tab has shrunk since.
public func reopened(_ panes: [PaneID], pane: PaneID, at index: Int) -> [PaneID] {
    guard !panes.contains(pane) else { return panes }
    var out = panes
    out.insert(pane, at: min(index, panes.count))
    return out
}
