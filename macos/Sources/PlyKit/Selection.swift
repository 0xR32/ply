import Foundation

/// A cell by absolute line (scrollback and live screen counted together) and column.
public struct Pos: Hashable, Comparable, Sendable {
    public var line: UInt64
    public var col: UInt16

    public init(_ line: UInt64, _ col: UInt16) {
        self.line = line
        self.col = col
    }

    public static func < (a: Pos, b: Pos) -> Bool {
        a.line != b.line ? a.line < b.line : a.col < b.col
    }
}

public struct Selection: Equatable, Sendable {
    public var anchor: Pos
    public var head: Pos

    public init(anchor: Pos, head: Pos) {
        self.anchor = anchor
        self.head = head
    }

    public static func at(_ pos: Pos) -> Selection {
        Selection(anchor: pos, head: pos)
    }

    /// Start and end in reading order, both inclusive.
    public var ordered: (start: Pos, end: Pos) {
        anchor <= head ? (anchor, head) : (head, anchor)
    }
}

/// A link's cells: absolute line and the first and last column on it.
public struct Segment: Equatable, Sendable {
    public var line: UInt64
    public var first: UInt16
    public var last: UInt16

    public init(_ line: UInt64, _ first: UInt16, _ last: UInt16) {
        self.line = line
        self.first = first
        self.last = last
    }
}

/// The row's text and, per scalar, the column it sits in; spacer cells add nothing and an empty cell is a space.
private func rowText(_ row: ReplicaRow) -> (text: [Unicode.Scalar], cols: [UInt16]) {
    var text: [Unicode.Scalar] = []
    var cols: [UInt16] = []
    for (x, cell) in row.cells.enumerated() where !cell.isSpacer {
        let col = UInt16(clamping: x)
        let base = Unicode.Scalar(cell.codepoint).flatMap { $0.value == 0 ? nil : $0 }
        text.append(base ?? " ")
        cols.append(col)
        for e in cell.extra {
            guard let u = Unicode.Scalar(e) else { continue }
            text.append(u)
            cols.append(col)
        }
    }
    return (text, cols)
}

/// The selected text: rows joined with newlines except after a soft-wrapped row, each line's trailing blanks trimmed.
public func copyText(_ r: Replica, _ sel: Selection) -> String {
    let (start, end) = sel.ordered
    var out = String.UnicodeScalarView()
    for line in start.line...end.line {
        let row = r.row(atLine: line)
        if let row {
            let (text, cols) = rowText(row)
            let from = line == start.line ? start.col : 0
            let to = line == end.line ? end.col : UInt16.max
            var piece: [Unicode.Scalar] = []
            for (ch, c) in zip(text, cols) where c >= from && c <= to { piece.append(ch) }
            while let last = piece.last, last.properties.isWhitespace { piece.removeLast() }
            out.append(contentsOf: piece)
        }
        if line < end.line && row?.wrapped != true { out.append("\n") }
    }
    return String(out)
}

private func isWordChar(_ c: Unicode.Scalar) -> Bool {
    if c.properties.isAlphabetic { return true }
    switch c.properties.generalCategory {
    case .decimalNumber, .letterNumber, .otherNumber: return true
    default: return "_-./~:@%+#".unicodeScalars.contains(c)
    }
}

/// The word around `pos` (letters, digits and `_-./~:@%+#`), or the cell alone when it is not part of one.
public func wordAt(_ r: Replica, _ pos: Pos) -> Selection {
    guard let row = r.row(atLine: pos.line) else { return .at(pos) }
    let (text, cols) = rowText(row)
    guard let i = cols.lastIndex(where: { $0 <= pos.col }), isWordChar(text[i]) else { return .at(pos) }
    var a = i
    var b = i
    while a > 0 && isWordChar(text[a - 1]) { a -= 1 }
    while b + 1 < text.count && isWordChar(text[b + 1]) { b += 1 }
    return Selection(anchor: Pos(pos.line, cols[a]), head: Pos(pos.line, cols[b]))
}

private func lowered(_ c: Unicode.Scalar) -> Unicode.Scalar {
    if c.isASCII { return c.value >= 65 && c.value <= 90 ? Unicode.Scalar(UInt8(c.value + 32)) : c }
    return c.properties.lowercaseMapping.unicodeScalars.first ?? c
}

/// Every case-insensitive match of `query` in lines `from..<to`, oldest first, each from its first to its last cell.
public func find(_ r: Replica, _ query: String, from: UInt64, to: UInt64) -> [Selection] {
    let q = query.unicodeScalars.map(lowered)
    var out: [Selection] = []
    if q.isEmpty { return out }
    var line = from
    while line < to {
        defer { line += 1 }
        guard let row = r.row(atLine: line) else { continue }
        let (raw, cols) = rowText(row)
        let text = raw.map(lowered)
        var i = 0
        while i + q.count <= text.count {
            if text[i..<i + q.count].elementsEqual(q) {
                out.append(Selection(anchor: Pos(line, cols[i]), head: Pos(line, cols[i + q.count - 1])))
                i += q.count
            } else {
                i += 1
            }
        }
    }
    return out
}

private let maxWrappedRows: UInt64 = 64
private let httpsScheme = Array("https://".unicodeScalars)
private let httpScheme = Array("http://".unicodeScalars)

private func isURLChar(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 48...57, 65...90, 97...122: return true
    default: return "-._~:/?#[]@!$&'()*+,;=%".unicodeScalars.contains(c)
    }
}

private func unbalanced(_ url: ArraySlice<Unicode.Scalar>, _ open: Unicode.Scalar, _ close: Unicode.Scalar) -> Bool {
    url.reduce(0) { d, c in c == open ? d + 1 : c == close ? d - 1 : d } < 0
}

private func hasScheme(_ text: [Unicode.Scalar], at i: Int) -> Bool {
    [httpsScheme, httpScheme].contains { s in
        text.count - i >= s.count && text[i..<i + s.count].elementsEqual(s)
    }
}

/// The http(s) URL under `pos` in its soft-wrapped line, with the cells it covers; sentence punctuation and an unpartnered `)` or `]` at its end are left out.
public func linkAt(_ r: Replica, _ pos: Pos) -> (url: String, segments: [Segment])? {
    var first = pos.line
    while pos.line - first < maxWrappedRows && first > r.scrollbackBase && r.row(atLine: first - 1)?.wrapped == true {
        first -= 1
    }
    var text: [Unicode.Scalar] = []
    var at: [Pos] = []
    var line = first
    while let row = r.row(atLine: line) {
        let (t, cols) = rowText(row)
        at.append(contentsOf: cols.map { Pos(line, $0) })
        text.append(contentsOf: t)
        if !row.wrapped || line - first >= 2 * maxWrappedRows { break }
        line += 1
    }
    var i = 0
    while i < text.count {
        guard hasScheme(text, at: i) else {
            i += 1
            continue
        }
        var end = i
        while end < text.count && isURLChar(text[end]) { end += 1 }
        trim: while true {
            let url = text[i..<end]
            switch url.last {
            case ".", ",", ":", ";", "!", "?", "'", "*": end -= 1
            case ")" where unbalanced(url, "(", ")"): end -= 1
            case "]" where unbalanced(url, "[", "]"): end -= 1
            default: break trim
            }
        }
        if at[i] <= pos && pos <= at[end - 1] {
            var segments: [Segment] = []
            for p in at[i..<end] {
                if segments.last?.line == p.line {
                    segments[segments.count - 1].last = p.col
                } else {
                    segments.append(Segment(p.line, p.col, p.col))
                }
            }
            var url = String.UnicodeScalarView()
            url.append(contentsOf: text[i..<end])
            return (String(url), segments)
        }
        i = max(end, i + 1)
    }
    return nil
}
