import AppKit
import PlyKit
import SwiftUI

public enum PlyApp {
    @MainActor private static let delegate = AppDelegate()

    @MainActor public static func run() {
        Log.open()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }
}

/// The window, the menu bar and the ⌘ chords; every command acts on the model.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private var model: AppModel!

    func applicationDidFinishLaunching(_ n: Notification) {
        var failed: String?
        do {
            try Launcher.ensurePlyd()
        } catch {
            Log.error("cannot start plyd: \(error)")
            failed = "plyd did not start: \(error)"
        }
        let info = Bundle.main.infoDictionary
        let version = info?["PlyBuildId"] as? String ?? info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        model = AppModel(control: ControlClient(appVersion: version), fontSize: 12.5)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "ply"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "ply.main")
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(hex: Chrome.bar)
        window.minSize = NSSize(width: 640, height: 400)
        window.tabbingMode = .disallowed
        window.delegate = self
        window.contentView = NSHostingView(rootView: RootView(model: model))
        if !window.setFrameUsingName("ply.main"), let screen = NSScreen.main {
            window.setFrame(screen.visibleFrame, display: false)
        }
        window.setFrameAutosaveName("ply.main")
        NSApp.mainMenu = menuBar()
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            MainActor.assumeIsolated {
                if let self, self.window.isKeyWindow { self.model.command(e.modifierFlags.contains(.command)) }
            }
            return e
        }
        if ProcessInfo.processInfo.environment["PLY_WINDOW_FOCUS"] == "0" {
            window.orderFront(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        model.start()
        if let failed { model.show(notice: failed) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    /// A pane closed a moment ago is closed for good when the app goes.
    func applicationWillTerminate(_ n: Notification) { model?.closeNow() }

    func windowDidBecomeKey(_ n: Notification) {
        model?.watching = true
        model?.focusedController?.term.needsDisplay = true
    }

    func windowDidResignKey(_ n: Notification) {
        model?.watching = false
        model?.command(false)
        model?.focusedController?.term.needsDisplay = true
    }

    /// In full screen the empty toolbar slides down with the menu bar instead of taking a strip of the screen.
    func window(_ w: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        proposed.union(.autoHideToolbar)
    }

    // MARK: commands

    @objc func newPane(_ s: Any?) { model.openForm(.here) }
    @objc func newTab(_ s: Any?) { model.openForm(.screen) }
    @objc func closePane(_ s: Any?) { model.closeFocused() }
    @objc func find(_ s: Any?) { model.focusedController?.openFind() }
    @objc func toggleZoom(_ s: Any?) { if model.form == nil { model.toggleZoom() } else { model.startForm() } }
    @objc func showAll(_ s: Any?) { model.toggleOverview() }
    @objc func answerYes(_ s: Any?) { model.answer(true) }
    @objc func answerNo(_ s: Any?) { model.answer(false) }
    @objc func whereYouLeft(_ s: Any?) { model.toggleMark() }
    /// Typing is undone where text is typed; elsewhere the last closed pane comes back.
    @objc func undoClose(_ s: Any?) {
        if let editor { editor.undoManager?.undo() } else { model.undoClose() }
    }

    private var editor: NSTextView? { window.firstResponder as? NSTextView }
    @objc func bigger(_ s: Any?) { model.setFont(model.metrics.fontSize + 1) }
    @objc func smaller(_ s: Any?) { model.setFont(model.metrics.fontSize - 1) }
    @objc func actualSize(_ s: Any?) { model.setFont(12.5) }
    @objc func nextWaiting(_ s: Any?) { model.nextWaiting() }
    @objc func previousPane(_ s: Any?) { model.stepPane(-1) }
    @objc func nextPane(_ s: Any?) { model.stepPane(1) }
    @objc func paneLeft(_ s: Any?) { model.movePane(.left) }
    @objc func paneRight(_ s: Any?) { model.movePane(.right) }
    @objc func paneUp(_ s: Any?) { model.movePane(.up) }
    @objc func paneDown(_ s: Any?) { model.movePane(.down) }
    @objc func previousTab(_ s: Any?) { model.stepTab(-1) }
    @objc func nextTab(_ s: Any?) { model.stepTab(1) }
    @objc func accounts(_ s: Any?) { AccountMenu.show(model) }
    @objc func updatePanes(_ s: Any?) { model.updatePanes() }
    @objc func showTab(_ s: NSMenuItem) {
        let key = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil }
        if key?.isARepeat != true { model.digit(s.tag, chord: key != nil) }
    }

    private static let plyActions: Set<Selector> = [
        #selector(newPane(_:)), #selector(newTab(_:)), #selector(closePane(_:)), #selector(find(_:)),
        #selector(toggleZoom(_:)), #selector(bigger(_:)), #selector(smaller(_:)), #selector(actualSize(_:)),
        #selector(nextWaiting(_:)), #selector(previousPane(_:)), #selector(nextPane(_:)), #selector(paneLeft(_:)),
        #selector(paneRight(_:)), #selector(paneUp(_:)), #selector(paneDown(_:)), #selector(previousTab(_:)),
        #selector(nextTab(_:)), #selector(accounts(_:)), #selector(showTab(_:)), #selector(showAll(_:)), #selector(answerYes(_:)),
        #selector(answerNo(_:)), #selector(whereYouLeft(_:)), #selector(undoClose(_:)), #selector(updatePanes(_:)),
    ]
    /// What the form acts on while it is open: its folders, its start and its text.
    private static let formActions: Set<Selector> = [#selector(showTab(_:)), #selector(toggleZoom(_:)), #selector(undoClose(_:)), #selector(newPane(_:))]
    /// What needs a pane in view.
    private static let paneActions: Set<Selector> = [
        #selector(closePane(_:)), #selector(find(_:)), #selector(toggleZoom(_:)), #selector(previousPane(_:)), #selector(nextPane(_:)), #selector(paneLeft(_:)),
        #selector(paneRight(_:)), #selector(paneUp(_:)), #selector(paneDown(_:)), #selector(answerYes(_:)), #selector(answerNo(_:)), #selector(whereYouLeft(_:)),
    ]

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let a = item.action, Self.plyActions.contains(a) else { return true }
        guard model != nil, window.attachedSheet == nil else { return false }
        if a == #selector(undoClose(_:)) {
            item.title = editor == nil && !model.closings.isEmpty ? "Undo Close Pane" : "Undo"
            return editor?.undoManager?.canUndo ?? !model.closings.isEmpty
        }
        if let form = model.form {
            return Self.formActions.contains(a) && (a != #selector(showTab(_:)) || item.tag <= form.places.count)
        }
        if a == #selector(showTab(_:)) { return item.tag <= model.bar.count || model.pending != nil }
        if a == #selector(whereYouLeft(_:)) { return !model.overview && model.focusedController?.term.mark != nil }
        if Self.paneActions.contains(a) { return !model.overview && model.focusedController != nil }
        return true
    }

    // MARK: the menu bar

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target
        return i
    }

    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let m = NSMenu(title: title)
        for i in items { m.addItem(i) }
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        top.submenu = m
        return top
    }

    private func arrow(_ k: Int) -> String { String(Character(UnicodeScalar(k)!)) }

    private func menuBar() -> NSMenu {
        let bar = NSMenu()
        let me = self
        bar.addItem(menu("ply", [
            item("About ply", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", []),
            .separator(),
            item("Hide ply", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", []),
            .separator(),
            item("Quit ply", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        bar.addItem(menu("File", [
            item("New Pane", #selector(newPane(_:)), "n", target: me),
            item("New Tab", #selector(newTab(_:)), "t", target: me),
            .separator(),
            item("Close Pane", #selector(closePane(_:)), "w", [.command, .shift], target: me),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        bar.addItem(menu("Edit", [
            item("Undo", #selector(undoClose(_:)), "z", target: me),
            .separator(),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(find(_:)), "f", target: me),
        ]))
        bar.addItem(menu("View", [
            item("Show All Panes", #selector(showAll(_:)), "e", target: me),
            item("Bigger Pane", #selector(toggleZoom(_:)), "\r", target: me),
            .separator(),
            item("Bigger Text", #selector(bigger(_:)), "=", target: me),
            item("Smaller Text", #selector(smaller(_:)), "-", target: me),
            item("Actual Size", #selector(actualSize(_:)), "0", target: me),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))
        let folders = (1...9).map { n in
            let i = item("Folder \(n)", #selector(showTab(_:)), "\(n)", target: me)
            i.tag = n
            return i
        }
        bar.addItem(menu("Pane", [
            item("Next Pane Needing You", #selector(nextWaiting(_:)), "j", target: me),
            item("Answer Yes", #selector(answerYes(_:)), "y", target: me),
            item("Answer No", #selector(answerNo(_:)), ".", target: me),
            item("Where You Stopped Reading", #selector(whereYouLeft(_:)), "l", target: me),
            .separator(),
            item("Previous Pane", #selector(previousPane(_:)), "[", target: me),
            item("Next Pane", #selector(nextPane(_:)), "]", target: me),
            item("Pane on the Left", #selector(paneLeft(_:)), arrow(NSLeftArrowFunctionKey), target: me),
            item("Pane on the Right", #selector(paneRight(_:)), arrow(NSRightArrowFunctionKey), target: me),
            item("Pane Above", #selector(paneUp(_:)), arrow(NSUpArrowFunctionKey), target: me),
            item("Pane Below", #selector(paneDown(_:)), arrow(NSDownArrowFunctionKey), target: me),
            .separator(),
            item("Previous Folder", #selector(previousTab(_:)), "{", target: me),
            item("Next Folder", #selector(nextTab(_:)), "}", target: me),
        ] + [.separator()] + folders + [
            .separator(),
            item("Update Claude and Codex", #selector(updatePanes(_:)), "r", target: me),
            item("Accounts…", #selector(accounts(_:)), "a", [.command, .shift], target: me),
        ]))
        let window = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), "", []),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "", []),
        ])
        bar.addItem(window)
        NSApp.windowsMenu = window.submenu
        return bar
    }
}
