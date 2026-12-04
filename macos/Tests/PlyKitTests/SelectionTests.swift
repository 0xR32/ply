import Foundation
import Testing
@testable import PlyKit

private func screen(_ lines: [String], wrappedFirst: Bool) throws -> Replica {
    let rows = lines.enumerated().map { i, l in
        Row(index: Int32(i), wrapped: i == 0 && wrappedFirst, cells: l.unicodeScalars.map { Cell(codepoint: $0.value) })
    }
    return try replica(rows: rows, count: lines.count)
}

private func replica(rows: [Row], count: Int) throws -> Replica {
    let r = Replica()
    try r.apply(snapshot: Snapshot(
        seq: 1, cols: 80, rows: UInt16(count), cursor: Cursor(), modes: Modes(),
        scrollbackRows: 0, scrollbackBase: 0, styles: [], lines: rows
    ))
    return r
}

@Suite struct SelectionTests {
    @Test func copyJoinsRowsWithNewlinesExceptAfterASoftWrapAndTrimsTrailingBlanks() throws {
        let r = try screen(["hello wor", "ld   ", "next  "], wrappedFirst: true)
        let all = Selection(anchor: Pos(0, 0), head: Pos(2, 19))
        #expect(copyText(r, all) == "hello world\nnext")
        let middle = Selection(anchor: Pos(0, 6), head: Pos(0, 8))
        #expect(copyText(r, middle) == "wor")
    }

    @Test func aDoubleClickTakesTheWordWithPathCharacters() throws {
        let r = try screen(["see ~/src/app.rs now"], wrappedFirst: false)
        #expect(wordAt(r, Pos(0, 6)) == Selection(anchor: Pos(0, 4), head: Pos(0, 15)))
        #expect(wordAt(r, Pos(0, 3)) == Selection.at(Pos(0, 3)))
    }

    @Test func findIsCaseInsensitiveAndOldestFirst() throws {
        let r = try screen(["Error one", "no", "an error"], wrappedFirst: false)
        #expect(find(r, "error", from: 0, to: 3) == [
            Selection(anchor: Pos(0, 0), head: Pos(0, 4)),
            Selection(anchor: Pos(2, 3), head: Pos(2, 7)),
        ])
    }

    @Test func aLinkIsFoundUnderThePointerWithoutItsTrailingPunctuation() throws {
        let r = try screen(["see (https://ex.com/a_(b)). ok"], wrappedFirst: false)
        let link = try #require(linkAt(r, Pos(0, 10)))
        #expect(link.url == "https://ex.com/a_(b)")
        #expect(link.segments == [Segment(0, 5, 24)])
        #expect(linkAt(r, Pos(0, 1)) == nil)
    }

    @Test func aSoftWrappedLinkOpensWhole() throws {
        let r = try screen(["go https://exa", "mple.com/x now"], wrappedFirst: true)
        #expect(linkAt(r, Pos(1, 2))?.url == "https://example.com/x")
    }

    @Test func aWrappedLinkHasOneSegmentPerRow() throws {
        let r = try screen(["go https://exa", "mple.com/x now"], wrappedFirst: true)
        #expect(linkAt(r, Pos(0, 5))?.segments == [Segment(0, 3, 13), Segment(1, 0, 9)])
    }

    @Test func onlyHttpAndHttpsAreLinks() throws {
        let r = try screen(["ftp://ex.com/a and file:///x and http://ex.com/b."], wrappedFirst: false)
        #expect(linkAt(r, Pos(0, 8)) == nil)
        #expect(linkAt(r, Pos(0, 30)) == nil)
        #expect(linkAt(r, Pos(0, 40))?.url == "http://ex.com/b")
    }

    @Test func anUnpairedBracketAtTheEndIsLeftOut() throws {
        let r = try screen(["[text](https://ex.com/a) and https://ex.com/b[1]"], wrappedFirst: false)
        #expect(linkAt(r, Pos(0, 10))?.url == "https://ex.com/a")
        #expect(linkAt(r, Pos(0, 40))?.url == "https://ex.com/b[1]")
    }

    @Test func wideCellsCountOnceAndKeepTheirColumn() throws {
        let rows = [Row(index: 0, cells: [
            Cell(codepoint: 0x4E16, flags: Cell.wide), Cell(codepoint: 0, flags: Cell.spacer),
            Cell(codepoint: 0x20), Cell(codepoint: 0x65, extra: [0x301]), Cell(codepoint: 0x78),
        ])]
        let r = try replica(rows: rows, count: 1)
        #expect(copyText(r, Selection(anchor: Pos(0, 0), head: Pos(0, 79))) == "世 e\u{301}x")
        #expect(find(r, "x", from: 0, to: 1) == [Selection(anchor: Pos(0, 4), head: Pos(0, 4))])
        #expect(wordAt(r, Pos(0, 1)) == Selection(anchor: Pos(0, 0), head: Pos(0, 0)))
    }

    @Test func aBackwardsSelectionCopiesInReadingOrder() throws {
        let r = try screen(["one", "two"], wrappedFirst: false)
        #expect(copyText(r, Selection(anchor: Pos(1, 2), head: Pos(0, 1))) == "ne\ntwo")
    }

    @Test func anEmptyQueryOrRangeFindsNothing() throws {
        let r = try screen(["abc"], wrappedFirst: false)
        #expect(find(r, "", from: 0, to: 1).isEmpty)
        #expect(find(r, "a", from: 1, to: 0).isEmpty)
    }
}
