import AppKit
import PlyKit

/// macOS key events as the GhosttyKey codes and modifiers a KEY frame carries.
enum Keys {
    private static let named: [UInt16: UInt16] = [
        36: 58, 76: 58, 48: 64, 51: 53, 53: 120, 117: 68, 115: 71, 119: 69, 116: 74, 121: 73,
        126: 78, 125: 75, 123: 76, 124: 77,
    ]
    private static let function: [UInt16: UInt16] = [
        122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10,
        103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20,
    ]
    private static let punctuation: [Character: UInt16] = [
        "-": 46, "=": 16, "[": 3, "]": 4, "\\": 2, ";": 49, "'": 48, ",": 5, ".": 47, "/": 50, "`": 1,
    ]

    static let arrowUp = KeyEvent(key: 78)
    static let arrowDown = KeyEvent(key: 75)

    /// The key code and its unshifted character on the current layout; (0, 0) for a key ply has no code for.
    static func code(_ e: NSEvent) -> (UInt16, UInt32) {
        if e.keyCode == 49 { return (63, 32) }
        if let k = named[e.keyCode] { return (k, 0) }
        if let n = function[e.keyCode] { return (120 + n, 0) }
        guard let s = e.characters(byApplyingModifiers: [])?.lowercased(), s.unicodeScalars.count == 1,
              let u = s.unicodeScalars.first, !(0xF700...0xF8FF).contains(u.value) else { return (0, 0) }
        let c = Character(u)
        switch u.value {
        case 0x61...0x7A: return (20 + UInt16(u.value - 0x61), u.value)
        case 0x30...0x39: return (6 + UInt16(u.value - 0x30), u.value)
        default: return (punctuation[c] ?? 0, u.value)
        }
    }

    static func mods(_ f: NSEvent.ModifierFlags) -> Mods {
        var m: Mods = []
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.control) { m.insert(.ctrl) }
        if f.contains(.option) { m.insert(.alt) }
        if f.contains(.command) { m.insert(.super) }
        return m
    }

    /// The KEY frame for a press or repeat, with the text the input system produced; nil for a key with neither code nor text.
    static func event(_ e: NSEvent, text typed: String) -> KeyEvent? {
        let f = e.modifierFlags
        let (key, unshifted) = code(e)
        var consumed: Mods = []
        var text = ""
        if !f.contains(.control), !typed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            text = typed
            let base = Unicode.Scalar(unshifted).map { String(Character($0)) } ?? ""
            let baseShifted = f.contains(.shift) ? base.uppercased() : base
            if !text.isEmpty, f.contains(.option), text != baseShifted { consumed.insert(.alt) }
            if !text.isEmpty, f.contains(.shift), text != base { consumed.insert(.shift) }
        }
        if key == 0 && text.isEmpty { return nil }
        return KeyEvent(key: key, mods: mods(f).subtracting(.super), consumedMods: consumed, action: e.isARepeat ? .repeat : .press,
                        unshiftedCodepoint: unshifted, text: text)
    }
}
