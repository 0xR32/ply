import Foundation

public enum C2 {
    public static let version: UInt16 = 2
    public static let maxFrameLen = 1_048_576
    public static let maxHistoryRows: UInt16 = 1000
}

public enum ColorSpec: Equatable, Hashable, Sendable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct Style: Equatable, Hashable, Sendable {
    public var fg: ColorSpec = .default
    public var bg: ColorSpec = .default
    public var underlineColor: ColorSpec = .default
    public var attrs: UInt16 = 0

    public init() {}

    public var bold: Bool { attrs & 1 != 0 }
    public var faint: Bool { attrs & 2 != 0 }
    public var italic: Bool { attrs & 4 != 0 }
    public var underline: UInt8 { UInt8((attrs >> 3) & 7) }
    public var inverse: Bool { attrs & (1 << 7) != 0 }
    public var invisible: Bool { attrs & (1 << 8) != 0 }
    public var strikethrough: Bool { attrs & (1 << 9) != 0 }
}

public struct Cell: Equatable, Sendable {
    public static let wide: UInt8 = 1
    public static let spacer: UInt8 = 2
    public static let spacerHead: UInt8 = 4
    public static let grapheme: UInt8 = 8

    public var codepoint: UInt32
    public var style: UInt16
    public var flags: UInt8
    public var extra: [UInt32]

    public init(codepoint: UInt32, style: UInt16 = 0, flags: UInt8 = 0, extra: [UInt32] = []) {
        self.codepoint = codepoint
        self.style = style
        self.flags = flags
        self.extra = extra
    }

    public static let blank = Cell(codepoint: 0)

    public var isSpacer: Bool { flags & (Cell.spacer | Cell.spacerHead) != 0 }
    public var isWide: Bool { flags & Cell.wide != 0 }

    public var text: String {
        guard codepoint != 0 else { return " " }
        var s = String.UnicodeScalarView()
        if let u = Unicode.Scalar(codepoint) { s.append(u) }
        for e in extra { if let u = Unicode.Scalar(e) { s.append(u) } }
        return String(s)
    }
}

public struct Row: Equatable, Sendable {
    public var index: Int32
    public var wrapped: Bool
    public var cells: [Cell]

    public init(index: Int32, wrapped: Bool = false, cells: [Cell]) {
        self.index = index
        self.wrapped = wrapped
        self.cells = cells
    }
}

public struct Cursor: Equatable, Sendable {
    public var col: UInt16
    public var row: UInt16
    public var shape: UInt8
    public var flags: UInt8

    public init(col: UInt16 = 0, row: UInt16 = 0, shape: UInt8 = 1, flags: UInt8 = 1) {
        self.col = col
        self.row = row
        self.shape = shape
        self.flags = flags
    }

    public var visible: Bool { flags & 1 != 0 }
    public var blinking: Bool { flags & 2 != 0 }
}

public struct Modes: Equatable, Sendable {
    public var bits: UInt16
    public init(_ bits: UInt16 = 0) { self.bits = bits }
    public var altScreen: Bool { bits & 1 != 0 }
    public var cursorShown: Bool { bits & 2 != 0 }
    public var mouseReporting: Bool { bits & 4 != 0 }
    public var bracketedPaste: Bool { bits & 8 != 0 }
}

public struct Mods: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let shift = Mods(rawValue: 1)
    public static let ctrl = Mods(rawValue: 1 << 1)
    public static let alt = Mods(rawValue: 1 << 2)
    public static let `super` = Mods(rawValue: 1 << 3)
}

public enum KeyAction: UInt8, Sendable { case release = 0, press = 1, `repeat` = 2 }

public struct KeyEvent: Equatable, Sendable {
    public var key: UInt16
    public var mods: Mods
    public var consumedMods: Mods
    public var action: KeyAction
    public var composing: Bool
    public var unshiftedCodepoint: UInt32
    public var text: String

    public init(key: UInt16, mods: Mods = [], consumedMods: Mods = [], action: KeyAction = .press, composing: Bool = false, unshiftedCodepoint: UInt32 = 0, text: String = "") {
        self.key = key
        self.mods = mods
        self.consumedMods = consumedMods
        self.action = action
        self.composing = composing
        self.unshiftedCodepoint = unshiftedCodepoint
        self.text = text
    }
}

public struct MouseEvent: Equatable, Sendable {
    public var action: UInt8
    public var button: UInt8
    public var mods: Mods
    public var col: UInt16
    public var row: UInt16
    public var x: Float
    public var y: Float

    public init(action: UInt8, button: UInt8, mods: Mods, col: UInt16, row: UInt16, x: Float, y: Float) {
        self.action = action
        self.button = button
        self.mods = mods
        self.col = col
        self.row = row
        self.x = x
        self.y = y
    }
}

public struct Geometry: Equatable, Sendable {
    public var cols: UInt16
    public var rows: UInt16
    public var cellWidth: UInt16
    public var cellHeight: UInt16

    public init(cols: UInt16, rows: UInt16, cellWidth: UInt16, cellHeight: UInt16) {
        self.cols = cols
        self.rows = rows
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }

    public var fitsOneFrame: Bool {
        Int(cols) * Int(rows) * 7 + Int(rows) * 7 + 65_536 <= C2.maxFrameLen
    }
}

public struct Snapshot: Equatable, Sendable {
    public var seq: UInt64
    public var cols: UInt16
    public var rows: UInt16
    public var cursor: Cursor
    public var modes: Modes
    public var scrollbackRows: UInt32
    public var scrollbackBase: UInt64
    public var styles: [(UInt16, Style)]
    public var lines: [Row]

    public static func == (a: Snapshot, b: Snapshot) -> Bool {
        a.seq == b.seq && a.cols == b.cols && a.rows == b.rows && a.cursor == b.cursor && a.modes == b.modes
            && a.scrollbackRows == b.scrollbackRows && a.scrollbackBase == b.scrollbackBase
            && a.styles.elementsEqual(b.styles, by: { $0.0 == $1.0 && $0.1 == $1.1 }) && a.lines == b.lines
    }
}

public struct Delta: Equatable, Sendable {
    public var seq: UInt64
    public var cursor: Cursor
    public var modes: Modes
    public var scrollbackRows: UInt32
    public var scrollbackBase: UInt64
    public var styles: [(UInt16, Style)]
    public var lines: [Row]

    public static func == (a: Delta, b: Delta) -> Bool {
        a.seq == b.seq && a.cursor == b.cursor && a.modes == b.modes && a.scrollbackRows == b.scrollbackRows
            && a.scrollbackBase == b.scrollbackBase && a.styles.elementsEqual(b.styles, by: { $0.0 == $1.0 && $0.1 == $1.1 })
            && a.lines == b.lines
    }
}

public struct History: Equatable, Sendable {
    public var start: UInt64
    public var styles: [(UInt16, Style)]
    public var lines: [Row]

    public static func == (a: History, b: History) -> Bool {
        a.start == b.start && a.styles.elementsEqual(b.styles, by: { $0.0 == $1.0 && $0.1 == $1.1 }) && a.lines == b.lines
    }
}

public enum Frame: Equatable, Sendable {
    case attach(paneId: UInt64, geometry: Geometry, version: UInt16 = C2.version)
    case inputRaw(Data)
    case resize(Geometry)
    case fetchHistory(start: UInt64, count: UInt16)
    case ack(UInt64)
    case key(KeyEvent)
    case mouse(MouseEvent)
    case paste(allowUnsafe: Bool, text: String)
    case focus(Bool)
    case snapshot(Snapshot)
    case delta(Delta)
    case history(History)
    case title(String)
    case bell
    case exit(Int32)
    case pasteRejected
    case attachRefused(reason: UInt8, message: String)
    case clipboardWrite(String)
}

public enum C2Error: Error, Equatable, CustomStringConvertible {
    case tooLong(Int)
    case unknownKind(UInt8)
    case short(String)
    case invalid(String)

    public var description: String {
        switch self {
        case .tooLong(let n): "a frame of \(n) bytes passes the 1 MiB cap"
        case .unknownKind(let k): "unknown frame kind 0x\(String(k, radix: 16))"
        case .short(let what): "\(what) is cut short"
        case .invalid(let what): "invalid \(what)"
        }
    }
}

struct ByteWriter {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
    mutating func bytes(_ d: Data) { data.append(d) }
    mutating func text(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
}

struct ByteReader {
    let bytes: [UInt8]
    var pos = 0
    let what: String

    init(_ data: Data, what: String) {
        bytes = [UInt8](data)
        self.what = what
    }

    var remaining: Int { bytes.count - pos }

    mutating func need(_ n: Int) throws {
        if remaining < n { throw C2Error.short(what) }
    }

    mutating func u8() throws -> UInt8 {
        try need(1)
        defer { pos += 1 }
        return bytes[pos]
    }

    mutating func u16() throws -> UInt16 {
        try need(2)
        defer { pos += 2 }
        return UInt16(bytes[pos]) | UInt16(bytes[pos + 1]) << 8
    }

    mutating func u32() throws -> UInt32 {
        try need(4)
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(bytes[pos + i]) << (8 * i) }
        pos += 4
        return v
    }

    mutating func u64() throws -> UInt64 {
        try need(8)
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(bytes[pos + i]) << (8 * i) }
        pos += 8
        return v
    }

    mutating func bool() throws -> Bool {
        switch try u8() {
        case 0: return false
        case 1: return true
        default: throw C2Error.invalid("bool in \(what)")
        }
    }

    mutating func rest() -> [UInt8] {
        defer { pos = bytes.count }
        return Array(bytes[pos...])
    }

    mutating func restText() throws -> String {
        guard let s = String(bytes: rest(), encoding: .utf8) else { throw C2Error.invalid("UTF-8 in \(what)") }
        return s
    }

    func done() throws {
        if remaining != 0 { throw C2Error.invalid("\(remaining) bytes left over in \(what)") }
    }

    mutating func color() throws -> ColorSpec {
        let (t, a, b, c) = (try u8(), try u8(), try u8(), try u8())
        switch (t, a, b, c) {
        case (0, 0, 0, 0): return .default
        case (1, _, 0, 0): return .indexed(a)
        case (2, _, _, _): return .rgb(a, b, c)
        default: throw C2Error.invalid("colour in \(what)")
        }
    }

    mutating func styles() throws -> [(UInt16, Style)] {
        let n = try u16()
        var out: [(UInt16, Style)] = []
        out.reserveCapacity(Int(n))
        for _ in 0..<n {
            let id = try u16()
            if id == 0 { throw C2Error.invalid("style id 0 in \(what)") }
            var s = Style()
            s.fg = try color()
            s.bg = try color()
            s.underlineColor = try color()
            s.attrs = try u16()
            if s.attrs & 0xF800 != 0 || s.underline > 5 { throw C2Error.invalid("attrs in \(what)") }
            out.append((id, s))
        }
        return out
    }

    mutating func rows() throws -> [Row] {
        let n = try u16()
        var out: [Row] = []
        out.reserveCapacity(Int(n))
        for _ in 0..<n {
            let index = Int32(bitPattern: try u32())
            let flags = try u8()
            if flags > 1 { throw C2Error.invalid("row flags in \(what)") }
            let count = Int(try u16())
            var cells: [Cell] = []
            cells.reserveCapacity(count)
            for _ in 0..<count {
                let cp = try u32()
                let style = try u16()
                let f = try u8()
                if cp > 0x10FFFF || f & 0xF0 != 0 { throw C2Error.invalid("cell in \(what)") }
                var extra: [UInt32] = []
                if f & Cell.grapheme != 0 {
                    let k = Int(try u8())
                    if k == 0 { throw C2Error.invalid("empty grapheme in \(what)") }
                    extra.reserveCapacity(k)
                    for _ in 0..<k { extra.append(try u32()) }
                }
                cells.append(Cell(codepoint: cp, style: style, flags: f, extra: extra))
            }
            out.append(Row(index: index, wrapped: flags == 1, cells: cells))
        }
        return out
    }

    mutating func cursor() throws -> Cursor {
        let c = Cursor(col: try u16(), row: try u16(), shape: try u8(), flags: try u8())
        if c.shape > 3 || c.flags > 3 { throw C2Error.invalid("cursor in \(what)") }
        return c
    }
}

extension Frame {
    public var kind: UInt8 {
        switch self {
        case .attach: 0x10
        case .inputRaw: 0x11
        case .resize: 0x12
        case .fetchHistory: 0x13
        case .ack: 0x14
        case .key: 0x15
        case .mouse: 0x16
        case .paste: 0x17
        case .focus: 0x18
        case .snapshot: 0x20
        case .delta: 0x21
        case .history: 0x22
        case .title: 0x23
        case .bell: 0x24
        case .exit: 0x25
        case .pasteRejected: 0x26
        case .attachRefused: 0x27
        case .clipboardWrite: 0x28
        }
    }

    /// The whole frame with its header; plyd-bound kinds only, a plyd kind encodes as an empty payload.
    public func encode() -> Data {
        var w = ByteWriter()
        switch self {
        case let .attach(pane, g, v):
            w.u16(v)
            w.u64(pane)
            w.geometry(g)
        case .inputRaw(let d): w.bytes(d)
        case .resize(let g): w.geometry(g)
        case let .fetchHistory(start, count):
            w.u64(start)
            w.u16(count)
        case .ack(let seq): w.u64(seq)
        case .key(let k):
            w.u16(k.key)
            w.u16(k.mods.rawValue)
            w.u16(k.consumedMods.rawValue)
            w.u8(k.action.rawValue)
            w.u8(k.composing ? 1 : 0)
            w.u32(k.unshiftedCodepoint)
            w.text(k.text)
        case .mouse(let m):
            w.u8(m.action)
            w.u8(m.button)
            w.u16(m.mods.rawValue)
            w.u16(m.col)
            w.u16(m.row)
            w.f32(m.x)
            w.f32(m.y)
        case let .paste(unsafe, text):
            w.u8(unsafe ? 1 : 0)
            w.text(text)
        case .focus(let on): w.u8(on ? 1 : 0)
        case .snapshot, .delta, .history, .title, .bell, .exit, .pasteRejected, .attachRefused, .clipboardWrite:
            break
        }
        var out = ByteWriter()
        out.u32(UInt32(w.data.count))
        out.u8(kind)
        out.bytes(w.data)
        return out.data
    }

    /// Decodes one payload of `kind`. errors: an unknown kind, a short or over-long payload, an out-of-range value.
    public static func decode(kind: UInt8, payload: Data) throws -> Frame {
        if payload.count > C2.maxFrameLen { throw C2Error.tooLong(payload.count) }
        var r = ByteReader(payload, what: "frame 0x\(String(kind, radix: 16))")
        let frame: Frame
        switch kind {
        case 0x10:
            let v = try r.u16()
            frame = .attach(paneId: try r.u64(), geometry: try r.geometry(), version: v)
        case 0x11: frame = .inputRaw(Data(r.rest()))
        case 0x12: frame = .resize(try r.geometry())
        case 0x13: frame = .fetchHistory(start: try r.u64(), count: try r.u16())
        case 0x14: frame = .ack(try r.u64())
        case 0x15:
            let key = try r.u16()
            let mods = Mods(rawValue: try r.u16())
            let consumed = Mods(rawValue: try r.u16())
            guard let action = KeyAction(rawValue: try r.u8()) else { throw C2Error.invalid("key action") }
            let composing = try r.bool()
            let unshifted = try r.u32()
            frame = .key(KeyEvent(key: key, mods: mods, consumedMods: consumed, action: action, composing: composing, unshiftedCodepoint: unshifted, text: try r.restText()))
        case 0x16:
            let action = try r.u8()
            let button = try r.u8()
            let mods = Mods(rawValue: try r.u16())
            let col = try r.u16()
            let row = try r.u16()
            let x = Float(bitPattern: try r.u32())
            let y = Float(bitPattern: try r.u32())
            frame = .mouse(MouseEvent(action: action, button: button, mods: mods, col: col, row: row, x: x, y: y))
        case 0x17:
            let unsafe = try r.bool()
            frame = .paste(allowUnsafe: unsafe, text: try r.restText())
        case 0x18: frame = .focus(try r.bool())
        case 0x20:
            let seq = try r.u64()
            let cols = try r.u16()
            let rows = try r.u16()
            let cursor = try r.cursor()
            let modes = Modes(try r.u16())
            let sbRows = try r.u32()
            let sbBase = try r.u64()
            frame = .snapshot(Snapshot(seq: seq, cols: cols, rows: rows, cursor: cursor, modes: modes, scrollbackRows: sbRows, scrollbackBase: sbBase, styles: try r.styles(), lines: try r.rows()))
        case 0x21:
            let seq = try r.u64()
            let cursor = try r.cursor()
            let modes = Modes(try r.u16())
            let sbRows = try r.u32()
            let sbBase = try r.u64()
            frame = .delta(Delta(seq: seq, cursor: cursor, modes: modes, scrollbackRows: sbRows, scrollbackBase: sbBase, styles: try r.styles(), lines: try r.rows()))
        case 0x22:
            let start = try r.u64()
            frame = .history(History(start: start, styles: try r.styles(), lines: try r.rows()))
        case 0x23: frame = .title(try r.restText())
        case 0x24: frame = .bell
        case 0x25: frame = .exit(Int32(bitPattern: try r.u32()))
        case 0x26: frame = .pasteRejected
        case 0x27:
            let reason = try r.u8()
            frame = .attachRefused(reason: reason, message: try r.restText())
        case 0x28: frame = .clipboardWrite(try r.restText())
        default: throw C2Error.unknownKind(kind)
        }
        try r.done()
        return frame
    }

    /// Decodes a whole frame, header included. errors: as `decode(kind:payload:)`, or a length that disagrees with the bytes.
    public static func decode(_ whole: Data) throws -> Frame {
        let b = [UInt8](whole)
        guard b.count >= 5 else { throw C2Error.short("frame header") }
        let len = Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        guard len == b.count - 5 else { throw C2Error.invalid("frame length") }
        return try decode(kind: b[4], payload: Data(b[5...]))
    }
}

extension ByteWriter {
    mutating func geometry(_ g: Geometry) {
        u16(g.cols)
        u16(g.rows)
        u16(g.cellWidth)
        u16(g.cellHeight)
    }
}

extension ByteReader {
    mutating func geometry() throws -> Geometry {
        Geometry(cols: try u16(), rows: try u16(), cellWidth: try u16(), cellHeight: try u16())
    }
}
