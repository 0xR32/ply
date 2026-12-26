import CoreGraphics
import Foundation

/// One item of the top bar: a folder's tabs, shown as its screens of up to four panes each.
public struct Folder: Equatable, Sendable {
    public let name: String
    /// The screens as indices into the tabs, in tab order.
    public let screens: [Int]
    /// The panes of each screen.
    public let panes: [[PaneID]]

    public var ids: [PaneID] { panes.flatMap { $0 } }

    /// The read panes a bar of `limit` cells leaves out, so that the rest and a "+N" fit; never `focused` and never one that wants the user.
    public func folded(limit: Int, focused: PaneID?, state: (PaneID) -> CellState) -> [PaneID] {
        let all = ids
        guard all.count > limit else { return [] }
        return Array(all.filter { $0 != focused && state($0).quiet }.prefix(all.count - limit + 1))
    }
}

/// The folder a tab belongs to: the project of its first pane, nil until plyd knows it; a sign-in's tab stands alone under plyd's `name` for it.
public func home(of tab: [PaneID], name: String, infos: [PaneID: Pane]) -> String? {
    // plyd names every other tab after the directory it opened in, which for a worktree is not the project.
    name.hasSuffix(" sign-in") ? name : tab.lazy.compactMap { infos[$0] }.first?.project
}

/// The tabs grouped by folder, in the order the folders first appear; a tab without a home goes by its first pane for now, and one without panes is left out.
public func folders(tabs: [[PaneID]], homes: [String?], infos: [PaneID: Pane]) -> [Folder] {
    var order: [String] = []
    var screens: [String: [Int]] = [:]
    for i in tabs.indices where !tabs[i].isEmpty {
        let first = tabs[i].lazy.compactMap { infos[$0] }.first
        let name = (homes.indices.contains(i) ? homes[i] : nil) ?? first.map { $0.project ?? $0.cwd.split(separator: "/").last.map(String.init) ?? "/" } ?? "Tab \(i + 1)"
        if screens[name] == nil { order.append(name) }
        screens[name, default: []].append(i)
    }
    return order.map { name in
        let s = screens[name] ?? []
        return Folder(name: name, screens: s, panes: s.map { tabs[$0] })
    }
}

/// Where a pane sits in the bar, both counted from 1: the digits ⌘ takes to go there.
public struct Address: Equatable, Sendable {
    public let folder: Int
    public let pane: Int

    public init(folder: Int, pane: Int) {
        self.folder = folder
        self.pane = pane
    }

    public var text: String { "\(folder).\(pane)" }
}

public enum Direction: CaseIterable, Sendable {
    case left, right, up, down

    public var arrow: String {
        switch self {
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }
}

extension [Folder] {
    public func address(of id: PaneID) -> Address? {
        for (f, folder) in enumerated() {
            if let p = folder.ids.firstIndex(of: id) { return Address(folder: f + 1, pane: p + 1) }
        }
        return nil
    }

    public func index(ofTab tab: Int) -> Int? { firstIndex { $0.screens.contains(tab) } }

    /// The first screen a new pane fits on: `tab` itself, else another of its folder; nil when all hold `limit`.
    public func room(from tab: Int, limit: Int, held: ([PaneID]) -> Int) -> Int? {
        guard let f = index(ofTab: tab) else { return nil }
        return ([tab] + self[f].screens).first { t in self[f].screens.firstIndex(of: t).map { held(self[f].panes[$0]) < limit } ?? false }
    }

    /// The address a pane added to `tab` gets.
    public func next(inTab tab: Int) -> Address? {
        guard let f = index(ofTab: tab), let s = self[f].screens.firstIndex(of: tab) else { return nil }
        return Address(folder: f + 1, pane: self[f].panes[...s].reduce(0) { $0 + $1.count } + 1)
    }

    /// The tab of the same folder one screen up or down.
    public func screen(_ dir: Direction, of tab: Int) -> Int? {
        guard let f = index(ofTab: tab), let i = self[f].screens.firstIndex(of: tab) else { return nil }
        let next = dir == .down ? i + 1 : dir == .up ? i - 1 : i
        return next != i && self[f].screens.indices.contains(next) ? self[f].screens[next] : nil
    }

    /// The side `to` lies on seen from `from`: left or right for another folder, up or down for a screen of the same one.
    public func side(from: Int, to: Int) -> Direction? {
        guard from != to, let a = index(ofTab: from), let b = index(ofTab: to) else { return nil }
        return a == b ? (to > from ? .down : .up) : (b > a ? .right : .left)
    }
}

/// Ruling R58: columns have neighbours left and right only; the four quadrants within the row and the column; no wrap. With one pane grown, all stand in a row.
public func neighbour(of i: Int, count n: Int, _ dir: Direction, grown: Bool = false) -> Int? {
    switch (n, dir) {
    case (4, .left) where grown: i > 0 ? i - 1 : nil
    case (4, .right) where grown: i + 1 < n ? i + 1 : nil
    case (4, _) where grown: nil
    case (4, .left) where i % 2 == 1: i - 1
    case (4, .right) where i % 2 == 0: i + 1
    case (4, .up) where i >= 2: i - 2
    case (4, .down) where i < 2: i + 2
    case (2...3, .left) where i > 0: i - 1
    case (2...3, .right) where i + 1 < n: i + 1
    default: nil
    }
}

/// The panes' frames on a screen of `size`: columns up to three, quadrants for four; whole points, the last of a row or column takes the rest.
public func paneRects(count: Int, in size: CGSize, gutter: CGFloat) -> [CGRect] {
    guard count > 0 else { return [] }
    let cols = count == 4 ? 2 : count, rows = count == 4 ? 2 : 1
    func split(_ total: CGFloat, _ n: Int) -> [(at: CGFloat, length: CGFloat)] {
        let each = max(((total - gutter * CGFloat(n - 1)) / CGFloat(n)).rounded(.down), 0)
        return (0..<n).map { i in
            let at = CGFloat(i) * (each + gutter)
            return (at, i == n - 1 ? max(total - at, 0) : each)
        }
    }
    let xs = split(size.width, cols), ys = split(size.height, rows)
    return (0..<count).map { i in
        let x = xs[i % cols], y = ys[i / cols]
        return CGRect(x: x.at, y: y.at, width: x.length, height: y.length)
    }
}

/// The frames with pane `grown` as wide as possible and the others as slivers, all in their order.
public func grownRects(count: Int, grown: Int, in size: CGSize, gutter: CGFloat, sliver: CGFloat) -> [CGRect] {
    var x: CGFloat = 0
    return (0..<count).map { i in
        let w = i == grown ? max(size.width - CGFloat(count - 1) * (sliver + gutter), 0) : sliver
        defer { x += w + gutter }
        return CGRect(x: x, y: 0, width: w, height: size.height)
    }
}

/// A folder the new-pane form offers by name.
public struct Place: Equatable, Sendable {
    public let name: String
    public let path: String
}

/// The form's folders: the bar's in its order, so that they keep their digits, then recent ones; folder `here` keeps the directory `start` the user is in.
public func places(_ bar: [Folder], infos: [PaneID: Pane], here: Int?, start: String, recents: [String], limit: Int) -> [Place] {
    func last(_ path: String, _ n: Int) -> String { path.split(separator: "/").suffix(n).joined(separator: "/") }
    var out: [Place] = []
    for (i, f) in bar.enumerated() {
        let panes = f.ids.compactMap { infos[$0] }
        guard let p = panes.first(where: { $0.gitWorktree == nil && $0.worktreeSeen == nil }) ?? panes.first else { continue }
        out.append(Place(name: f.name, path: i == here ? start : p.cwd))
    }
    for path in (here == nil ? [start] : []) + recents where !out.contains(where: { $0.path == path }) {
        let name = last(path, 1)
        out.append(Place(name: name.isEmpty ? "/" : out.contains { $0.name == name } ? last(path, 2) : name, path: path))
    }
    return Array(out.prefix(limit))
}

/// A worktree's name from the first words of what it is for, else from the time.
public func worktreeName(prompt: String, at time: String) -> String {
    let words = prompt.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    let name = String(words.prefix(5).joined(separator: "-").prefix(40))
    return name.isEmpty ? "work-\(time)" : name
}

/// What a pane's cell in the bar says.
public enum CellState: Equatable, Sendable {
    case needsYou
    /// Running, with the done share of its plan.
    case running(Double)
    /// A turn that ended while the user was elsewhere, with its plan done or without.
    case finished(planDone: Bool)
    case yourTurn(planDone: Bool)
    case shell
    case failed
    case ended

    public init(_ p: Pane, unread: Bool) {
        switch p.status {
        case .waitingPermission, .waitingInput: self = .needsYou
        case .exited: self = (p.exitCode ?? 0) == 0 ? .ended : .failed
        case .lost: self = .ended
        case _ where p.cli == .shell: self = .shell
        case .starting, .running:
            let done = p.progress.map { $0.total > 0 ? Double($0.done) / Double($0.total) : 0 } ?? 0
            self = .running(min(done, 1))
        case .idle: self = unread ? .finished(planDone: p.planDone) : .yourTurn(planDone: p.planDone)
        }
    }

    /// Nothing here waits for the user or works for them.
    public var quiet: Bool {
        switch self {
        case .yourTurn, .shell, .ended: true
        case .needsYou, .running, .finished, .failed: false
        }
    }
}

/// Whether going from `old` to `new` ended an agent's turn.
public func turnEnded(_ cli: Cli, from old: PaneStatus, to new: PaneStatus) -> Bool {
    cli != .shell && new == .idle && [.running, .waitingPermission, .waitingInput].contains(old)
}
