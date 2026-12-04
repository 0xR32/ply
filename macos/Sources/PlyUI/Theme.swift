import AppKit
import CoreText
import PlyKit
import SwiftUI

/// The chrome's colours: flat dark surfaces a step apart, hairlines, and the status hues.
enum Chrome {
    static let bar: UInt32 = 0x16181F
    static let header: UInt32 = 0x111319
    static let headerFocus: UInt32 = 0x171A22
    static let term: UInt32 = 0x0C0E14
    static let text: UInt32 = 0xE6E8EF
    static let text2: UInt32 = 0xA4A9B8
    static let text3: UInt32 = 0x7C8294
    static let amber: UInt32 = 0xF2B35B
    static let mint: UInt32 = 0x7FD4B0
    static let red: UInt32 = 0xF07A6A
    static let idle: UInt32 = 0x5C6273
    static let hairline = Color.white.opacity(0.08)
    static let barHeight: CGFloat = 38
    /// The window buttons' inset from the window's left edge, as far in as their margin from its top.
    static let lightsInset: CGFloat = 12
    static let barLeading: CGFloat = 82
    static let paneBorder: CGFloat = 2
    static let paneRadius: CGFloat = 8
    static let gutter: CGFloat = 6
}

extension Color {
    init(hex: UInt32, _ alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

extension NSColor {
    convenience init(hex: UInt32, _ alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Rgb {
    var cg: CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
    var hex: UInt32 { UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }
}

enum Fonts {
    static let mono = "Geist Mono"
    nonisolated(unsafe) static var registered = false

    /// Registers the bundled Geist Mono once; Menlo stands in when it cannot be found.
    static func register() {
        if registered { return }
        registered = true
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../assets/fonts").standardizedFileURL
        let dirs = [Bundle.main.resourceURL?.appendingPathComponent("Fonts"), repo].compactMap { $0 }
        for dir in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            let fonts = files.filter { $0.pathExtension == "ttf" && $0.lastPathComponent.hasPrefix("GeistMono") }
            if fonts.isEmpty { continue }
            for f in fonts { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
            return
        }
        Log.warn("Geist Mono not found; Menlo stands in")
    }

    static var family: String {
        register()
        let f = CTFontCreateWithName(mono as CFString, 12, nil)
        return (CTFontCopyFamilyName(f) as String) == mono ? mono : "Menlo"
    }
}

/// The terminal cell at a text size: the advance of `m` wide and round(1.3 × size) high.
struct Metrics: Equatable {
    let fontSize: CGFloat
    let cellW: CGFloat
    let cellH: CGFloat
    let ascent: CGFloat
    let descent: CGFloat

    static func at(_ size: CGFloat) -> Metrics {
        let font = CTFontCreateWithName(Fonts.family as CFString, size, nil)
        var glyph = CGGlyph(0)
        var ch: UniChar = 0x6D
        CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &adv, 1)
        let w = adv.width > 0 ? adv.width : size * 0.6
        return Metrics(fontSize: size, cellW: w, cellH: (size * 1.3).rounded(), ascent: CTFontGetAscent(font), descent: CTFontGetDescent(font))
    }
}

/// The monospaced faces a terminal row draws with, by weight and slant.
final class TermFonts {
    let regular: CTFont
    let bold: CTFont
    let italic: CTFont
    let boldItalic: CTFont

    init(size: CGFloat) {
        let family = Fonts.family
        func face(bold: Bool, italic: Bool) -> CTFont {
            let traits: [CFString: Any] = [kCTFontWeightTrait: bold ? NSFont.Weight.semibold.rawValue : NSFont.Weight.regular.rawValue]
            let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: traits]
            let f = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attrs as CFDictionary), size, nil)
            guard italic else { return f }
            if let real = CTFontCreateCopyWithSymbolicTraits(f, size, nil, .traitItalic, .traitItalic) { return real }
            var skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
            return CTFontCreateCopyWithAttributes(f, size, &skew, nil)
        }
        regular = face(bold: false, italic: false)
        bold = face(bold: true, italic: false)
        italic = face(bold: false, italic: true)
        boldItalic = face(bold: true, italic: true)
    }

    func font(bold b: Bool, italic i: Bool) -> CTFont {
        switch (b, i) {
        case (false, false): regular
        case (true, false): bold
        case (false, true): italic
        case (true, true): boldItalic
        }
    }
}

extension Pane {
    /// The header's status: its words and colour; nil colour means the accent.
    var chip: (label: String, color: UInt32?) {
        switch status {
        case .starting: ("Starting", Chrome.text2)
        case .running where cli != .shell: ("Running", nil)
        case .waitingPermission, .waitingInput: ("Needs you", Chrome.amber)
        case .idle where planDone: ("Done", Chrome.mint)
        case .exited: (exitCode ?? 0) == 0 ? ("Exited 0", Chrome.text3) : ("Exited \(exitCode ?? 0)", Chrome.red)
        case .lost: ("Lost", Chrome.text2)
        default: cli == .shell ? (shellName, Chrome.text3) : ("Your turn", Chrome.text2)
        }
    }
}

let shellName: String = {
    (ProcessInfo.processInfo.environment["SHELL"] ?? "sh").split(separator: "/").last.map(String.init) ?? "sh"
}()

/// The tab's dot: amber if a pane needs you, accent if one runs, mint if all are done or shells, else grey.
func tabDot(_ panes: [Pane], accent: UInt32) -> UInt32 {
    if panes.contains(where: \.needsYou) { return Chrome.amber }
    if panes.contains(where: { $0.status == .running && $0.cli != .shell }) { return accent }
    if !panes.isEmpty && panes.allSatisfy({ $0.planDone || $0.cli == .shell }) { return Chrome.mint }
    return Chrome.idle
}
