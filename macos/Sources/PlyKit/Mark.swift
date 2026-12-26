import Foundation

/// What a pane showed when the user stopped reading it, to tell later where new output begins.
public struct Mark: Sendable {
    public enum Found: Equatable, Sendable {
        case same
        /// New output begins at absolute `line` and added `count` lines.
        case fresh(line: UInt64, count: UInt64)
        /// The scrollback page around `line` has to come first.
        case missing(line: UInt64)
        /// The replica has no screen yet.
        case waiting
    }

    public let at: Date
    private let cols: UInt16
    private let top: UInt64
    private let rows: [String]
    private let end: UInt64

    /// nil without a screen and on the alternate screen, which has no scrollback to go back in.
    public init?(_ r: Replica, at: Date) {
        guard r.hasScreen, !r.modes.altScreen else { return nil }
        self.at = at
        cols = r.cols
        top = r.firstLiveLine
        rows = r.screenText()
        end = Self.end(of: r)
    }

    public func compared(with r: Replica) -> Found {
        guard r.hasScreen else { return .waiting }
        let now = Self.end(of: r)
        guard r.cols == cols, !r.modes.altScreen, now > end, top >= r.scrollbackBase else { return .same }
        for (i, row) in rows.enumerated() {
            let line = top + UInt64(i)
            guard line < end else { break }
            guard let there = r.row(atLine: line) else { return .missing(line: line) }
            // A screen that kept nothing was redrawn, so no line of it says where the reading stopped.
            if Replica.text(of: there.cells) != row { return i == 0 ? .same : .fresh(line: line, count: now - end) }
        }
        return .fresh(line: end, count: now - end)
    }

    /// The line after the last one with text.
    private static func end(of r: Replica) -> UInt64 {
        r.firstLiveLine + UInt64((r.lines.lastIndex { !Replica.text(of: $0.cells).isEmpty } ?? -1) + 1)
    }
}
