import Foundation

public struct ReplicaRow: Equatable, Sendable {
    public var wrapped: Bool
    public var cells: [Cell]
    public var generation: UInt64

    public static let empty = ReplicaRow(wrapped: false, cells: [], generation: 0)
}

public enum ReplicaError: Error, Equatable, CustomStringConvertible {
    case noSnapshot
    case sequenceRegressed(last: UInt64, got: UInt64)
    case baseRegressed(last: UInt64, got: UInt64)
    case rowOutOfRange(Int32)
    case rowTooWide(Int32)

    public var description: String {
        switch self {
        case .noSnapshot: "an update arrived before the first Snapshot"
        case let .sequenceRegressed(last, got): "sequence \(got) after \(last)"
        case let .baseRegressed(last, got): "scrollback base \(got) after \(last)"
        case .rowOutOfRange(let i): "row \(i) outside the screen"
        case .rowTooWide(let i): "row \(i) wider than the grid"
        }
    }
}

/// A pane's screen as plyd's Snapshots, Deltas and History pages built it; not thread-safe, callers lock.
public final class Replica {
    public private(set) var cols: UInt16 = 0
    public private(set) var rows: UInt16 = 0
    public private(set) var lines: [ReplicaRow] = []
    public private(set) var cursor = Cursor()
    public private(set) var modes = Modes()
    public private(set) var scrollbackRows: UInt32 = 0
    public private(set) var scrollbackBase: UInt64 = 0
    public private(set) var history: [UInt64: ReplicaRow] = [:]
    public private(set) var lastSeq: UInt64?
    public private(set) var styles: [UInt16: Style] = [:]
    private var generation: UInt64 = 0

    public init() {}

    public var hasScreen: Bool { lastSeq != nil }

    /// Forgets everything; a re-attach starts its sequence numbers and styles over.
    public func reset() {
        lastSeq = nil
        styles.removeAll()
        history.removeAll()
    }

    /// The absolute line of live screen row 0.
    public var firstLiveLine: UInt64 { scrollbackBase + UInt64(scrollbackRows) }

    public func style(_ id: UInt16) -> Style {
        id == 0 ? Style() : styles[id] ?? Style()
    }

    /// The row at absolute `line`: fetched scrollback or the live screen; nil for a line not fetched yet.
    public func row(atLine line: UInt64) -> ReplicaRow? {
        if line >= firstLiveLine {
            let y = Int(line - firstLiveLine)
            return y < lines.count ? lines[y] : nil
        }
        return line >= scrollbackBase ? history[line] : nil
    }

    public func apply(_ frame: Frame) throws {
        switch frame {
        case .snapshot(let s): try apply(snapshot: s)
        case .delta(let d): try apply(delta: d)
        case .history(let h): try apply(history: h)
        default: break
        }
    }

    public func apply(snapshot s: Snapshot) throws {
        try checkSeq(s.seq)
        var table: [UInt16: Style] = [:]
        for (id, st) in s.styles { table[id] = st }
        var made = [ReplicaRow](repeating: .empty, count: Int(s.rows))
        for row in s.lines {
            guard row.index >= 0, row.index < Int32(s.rows) else { throw ReplicaError.rowOutOfRange(row.index) }
            guard row.cells.count <= Int(s.cols) else { throw ReplicaError.rowTooWide(row.index) }
            made[Int(row.index)] = ReplicaRow(wrapped: row.wrapped, cells: row.cells, generation: nextGeneration())
        }
        cols = s.cols
        rows = s.rows
        lines = made.map { $0.generation == 0 ? ReplicaRow(wrapped: false, cells: [], generation: nextGeneration()) : $0 }
        styles = table
        cursor = s.cursor
        modes = s.modes
        scrollbackRows = s.scrollbackRows
        scrollbackBase = s.scrollbackBase
        history.removeAll(keepingCapacity: true)
        lastSeq = s.seq
    }

    public func apply(delta d: Delta) throws {
        guard lastSeq != nil else { throw ReplicaError.noSnapshot }
        try checkSeq(d.seq)
        if d.scrollbackBase < scrollbackBase { throw ReplicaError.baseRegressed(last: scrollbackBase, got: d.scrollbackBase) }
        for row in d.lines {
            guard row.index >= 0, row.index < Int32(rows) else { throw ReplicaError.rowOutOfRange(row.index) }
            guard row.cells.count <= Int(cols) else { throw ReplicaError.rowTooWide(row.index) }
        }
        for (id, st) in d.styles { styles[id] = st }
        for row in d.lines {
            lines[Int(row.index)] = ReplicaRow(wrapped: row.wrapped, cells: row.cells, generation: nextGeneration())
        }
        cursor = d.cursor
        modes = d.modes
        scrollbackRows = d.scrollbackRows
        if d.scrollbackBase != scrollbackBase {
            history = history.filter { $0.key >= d.scrollbackBase }
        }
        scrollbackBase = d.scrollbackBase
        lastSeq = d.seq
    }

    public func apply(history h: History) throws {
        guard lastSeq != nil else { throw ReplicaError.noSnapshot }
        for (id, st) in h.styles { styles[id] = st }
        for (i, row) in h.lines.enumerated() {
            let line = h.start + UInt64(i)
            guard line >= scrollbackBase else { continue }
            guard row.cells.count <= Int(cols) else { throw ReplicaError.rowTooWide(row.index) }
            history[line] = ReplicaRow(wrapped: row.wrapped, cells: row.cells, generation: nextGeneration())
        }
    }

    public func screenText() -> [String] {
        lines.map { Replica.text(of: $0.cells) }
    }

    /// A row's text with spacer halves skipped and trailing blanks trimmed.
    public static func text(of cells: [Cell]) -> String {
        var s = String.UnicodeScalarView()
        for c in cells where !c.isSpacer {
            s.append(c.codepoint == 0 ? " " : Unicode.Scalar(c.codepoint) ?? " ")
            for e in c.extra { if let u = Unicode.Scalar(e) { s.append(u) } }
        }
        var text = String(s)
        while text.last == " " { text.removeLast() }
        return text
    }

    private func checkSeq(_ seq: UInt64) throws {
        if let last = lastSeq, seq <= last { throw ReplicaError.sequenceRegressed(last: last, got: seq) }
    }

    private func nextGeneration() -> UInt64 {
        generation += 1
        return generation
    }
}
