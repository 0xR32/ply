import AppKit
import SwiftUI

/// An AppKit text or search field whose ↑, ↓, ⏎ and esc the caller can take before the field editor does.
struct KeyField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var search = false
    var focus = 0
    var onChange: (String) -> Void = { _ in }
    var onUp: (() -> Bool)?
    var onDown: (() -> Bool)?
    var onReturn: (() -> Bool)?
    var onEscape: (() -> Bool)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = search ? NSSearchField() : NSTextField()
        f.placeholderString = placeholder
        f.stringValue = text
        f.delegate = context.coordinator
        if search {
            f.bezelStyle = .roundedBezel
        } else {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
        }
        f.lineBreakMode = .byTruncatingHead
        f.cell?.sendsActionOnEndEditing = false
        (f.cell as? NSSearchFieldCell)?.sendsSearchStringImmediately = true
        context.coordinator.focused = focus
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        if context.coordinator.focused != focus {
            context.coordinator.focused = focus
            DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: KeyField
        var focused = 0

        init(_ p: KeyField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = f.stringValue
            parent.onChange(f.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveUp(_:)): parent.onUp?() ?? false
            case #selector(NSResponder.moveDown(_:)): parent.onDown?() ?? false
            case #selector(NSResponder.insertNewline(_:)): parent.onReturn?() ?? false
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape?() ?? false
            default: false
            }
        }
    }
}
