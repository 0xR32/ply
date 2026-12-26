import CoreGraphics

/// Every pane at once, each folder's screens stacked in a column of their own under its name.
public struct Overview: Equatable, Sendable {
    /// Where each folder's name goes, in the bar's order.
    public var titles: [CGRect] = []
    public var panes: [PaneID: CGRect] = [:]
    /// Taller than the room when the folders do not fit, so that it scrolls.
    public var size: CGSize
}

/// The least height of a pane in the overview: its head and a few lines.
public let overviewMinimum: CGFloat = 130

public func overview(_ bar: [Folder], in size: CGSize) -> Overview {
    var out = Overview(size: size)
    guard !bar.isEmpty else { return out }
    let side: CGFloat = 18, gap: CGFloat = 14, title: CGFloat = 30
    let cols = bar.count == 1 ? 1 : bar.count < 5 ? 2 : 3
    let width = (size.width - side * CGFloat(cols + 1)) / CGFloat(cols)
    let rows = stride(from: 0, to: bar.count, by: cols).map { $0..<min($0 + cols, bar.count) }
    func depth(_ ids: [PaneID]) -> CGFloat { ids.count > 3 ? 2 : 1 }
    let gaps = rows.map { r in r.map { CGFloat(bar[$0].panes.count - 1) * gap }.max() ?? 0 }
    let units = rows.map { r in r.map { bar[$0].panes.reduce(0) { $0 + depth($1) } }.max() ?? 1 }
    let free = size.height - gap * CGFloat(rows.count + 1) - title * CGFloat(rows.count) - gaps.reduce(0, +)
    let unit = max(free / units.reduce(0, +), overviewMinimum + 3)
    var y = gap
    for (n, r) in rows.enumerated() {
        let tall = units[n] * unit + gaps[n]
        for (c, i) in r.enumerated() {
            let x = side + CGFloat(c) * (width + side), f = bar[i]
            out.titles.append(CGRect(x: x, y: y, width: width, height: title))
            let each = (tall - gap * CGFloat(f.panes.count - 1)) / f.panes.reduce(0) { $0 + depth($1) }
            var at = y + title
            for ids in f.panes {
                let h = each * depth(ids)
                for (id, rect) in zip(ids, paneRects(count: ids.count, in: CGSize(width: width, height: h), gutter: 6)) { out.panes[id] = rect.offsetBy(dx: x, dy: at) }
                at += h + gap
            }
        }
        y += title + tall + gap
    }
    out.size.height = max(size.height, y)
    return out
}
