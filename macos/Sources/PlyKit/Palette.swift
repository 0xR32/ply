import Foundation

public enum Accent {
    public static func hex(_ a: AccentName) -> UInt32 {
        switch a {
        case .blue: 0x8AB4FF
        case .mint: 0x7FD4B0
        case .violet: 0xB4A5FF
        case .sand: 0xE6D3A3
        }
    }
}

/// The terminal theme the app sends with `theme.set`, derived from the stored accent.
public func themeFor(_ settings: Settings) -> TerminalTheme {
    let accent = Rgb(hex: Accent.hex(settings.accent))
    let text = Rgb(hex: 0xE6E8EF)
    let term = Rgb(hex: 0x0C0E14)
    let ansi: [UInt32] = [
        0x0A0B10, 0xF07A6A, 0x7FD4B0, 0xF2B35B, 0x8AB4FF, 0xB4A5FF, 0x86CDBB, 0xE6E8EF,
        0x5C6273, 0xF49B8F, 0x9EDEC3, 0xF5C581, 0xB3CEFF, 0xD6CEFF, 0xA3D9CB, 0xFFFFFF,
    ]
    return TerminalTheme(
        ansi: ansi.map { Rgb(hex: $0) }, fg: text, bg: term, cursor: accent, cursorText: term,
        selectionBg: blend(accent, 0.25, over: term), selectionFg: text
    )
}

public func blend(_ top: Rgb, _ alpha: Double, over bottom: Rgb) -> Rgb {
    func mix(_ t: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(t) * alpha + Double(b) * (1 - alpha)).rounded()) }
    return Rgb(mix(top.r, bottom.r), mix(top.g, bottom.g), mix(top.b, bottom.b))
}

/// A pane's colours: the theme's ANSI 0–15 plus the xterm cube and grey ramp.
public struct Palette: Equatable, Sendable {
    public var theme: TerminalTheme
    private var table: [Rgb]

    public init(_ theme: TerminalTheme) {
        self.theme = theme
        let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
        var t = theme.ansi
        for i in 0..<216 { t.append(Rgb(levels[i / 36], levels[(i / 6) % 6], levels[i % 6])) }
        for i in 0..<24 { let v = UInt8(8 + 10 * i); t.append(Rgb(v, v, v)) }
        table = t
    }

    public func indexed(_ i: UInt8) -> Rgb { table[Int(i)] }

    public func resolve(_ c: ColorSpec, default d: Rgb) -> Rgb {
        switch c {
        case .default: d
        case .indexed(let i): indexed(i)
        case let .rgb(r, g, b): Rgb(r, g, b)
        }
    }
}
