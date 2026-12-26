import Foundation
import Testing
@testable import PlyKit

private func cells(_ s: String) -> [Cell] { s.unicodeScalars.map { Cell(codepoint: $0.value) } }

/// A pane of `rows` rows whose output is `lines`, the ones above the screen in the scrollback.
private func replica(_ lines: [String], rows: Int = 6, cols: UInt16 = 40, base: UInt64 = 0, alt: Bool = false, history: Bool = true) throws -> Replica {
    let r = Replica(), above = max(lines.count - rows, 0)
    let live = lines.dropFirst(above).enumerated().map { Row(index: Int32($0.offset), cells: cells($0.element)) }
    try r.apply(snapshot: Snapshot(seq: 1, cols: cols, rows: UInt16(rows), cursor: Cursor(), modes: Modes(alt ? 1 : 0), scrollbackRows: UInt32(above), scrollbackBase: base, styles: [], lines: live))
    if history, above > 0 { try r.apply(history: History(start: base, styles: [], lines: lines.prefix(above).enumerated().map { Row(index: Int32($0.offset), cells: cells($0.element)) })) }
    return r
}

private let then = ["one", "two", "", "────", "❯ ", "────"]

struct MarkTests {
    @Test func newOutputBeginsAtTheFirstLineThatChanged() throws {
        let m = try #require(Mark(try replica(then), at: .now))
        let now = try replica(["one", "two", "", "three", "four", "", "────", "❯ ", "────"])
        #expect(m.compared(with: now) == .fresh(line: 3, count: 3))
    }

    @Test func outputUnderAnUnchangedScreenBeginsBelowIt() throws {
        let m = try #require(Mark(try replica(["one", "two"]), at: .now))
        #expect(m.compared(with: try replica(["one", "two", "three", "four"])) == .fresh(line: 2, count: 2))
    }

    @Test func aSpinnerOrNothingNewLeavesNoMark() throws {
        let m = try #require(Mark(try replica(then), at: .now))
        #expect(m.compared(with: try replica(then)) == .same)
        #expect(m.compared(with: try replica(["one", "two", "✻ Baking…", "────", "❯ ", "────"])) == .same)
        #expect(m.compared(with: try replica(["one"])) == .same)
    }

    @Test func aReflowARedrawOrAnAlternateScreenLeavesNoMark() throws {
        let m = try #require(Mark(try replica(then), at: .now)), more = then + ["five", "six"]
        #expect(m.compared(with: try replica(more, cols: 39)) == .same)
        #expect(m.compared(with: try replica(["a", "b", "c", "d", "e", "f", "g", "h"])) == .same, "nothing it showed is still there")
        #expect(m.compared(with: try replica(more, alt: true)) == .same)
        #expect(Mark(try replica(then, alt: true), at: .now) == nil)
        #expect(Mark(Replica(), at: .now) == nil)
        #expect(m.compared(with: try replica(more, base: 4)) == .same, "the line is gone from the scrollback")
    }

    @Test func aLineNotHereYetIsAskedFor() throws {
        let m = try #require(Mark(try replica(then), at: .now))
        #expect(m.compared(with: try replica(then + ["five", "six"], history: false)) == .missing(line: 0))
        #expect(m.compared(with: Replica()) == .waiting)
    }
}
