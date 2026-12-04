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
    private var placingButtons = false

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
        watchWindowButtons()
        NSApp.mainMenu = menuBar()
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

    func windowDidBecomeKey(_ n: Notification) { model?.focusedController?.term.needsDisplay = true }
    func windowDidResignKey(_ n: Notification) { model?.focusedController?.term.needsDisplay = true }
    func windowDidExitFullScreen(_ n: Notification) { placeWindowButtons() }

    /// AppKit puts the window buttons back whenever it lays out the title bar, so each move is undone.
    private func watchWindowButtons() {
        for t in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(t) else { continue }
            b.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(windowButtonMoved(_:)), name: NSView.frameDidChangeNotification, object: b)
        }
        placeWindowButtons()
    }

    @objc private func windowButtonMoved(_ n: Notification) { placeWindowButtons() }

    private func placeWindowButtons() {
        guard !placingButtons, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let titlebar = close.superview else { return }
        placingButtons = true
        defer { placingButtons = false }
        let gap = mini.frame.minX - close.frame.minX
        for (i, b) in [close, mini, zoom].enumerated() {
            let fromTop = (Chrome.barHeight - b.frame.height) / 2
            let y = titlebar.isFlipped ? fromTop : max(titlebar.bounds.height - fromTop - b.frame.height, 0)
            let origin = NSPoint(x: Chrome.lightsInset + CGFloat(i) * gap, y: y)
            if b.frame.origin != origin { b.setFrameOrigin(origin) }
        }
    }

    // MARK: commands

    @objc func newPane(_ s: Any?) { model.openNewPane(.pane) }
    @objc func newTab(_ s: Any?) { model.openNewPane(.tab) }
    @objc func closePane(_ s: Any?) { model.closeFocused() }
    @objc func find(_ s: Any?) { model.focusedController?.openFind() }
    @objc func toggleZoom(_ s: Any?) { model.toggleZoom() }
    @objc func bigger(_ s: Any?) { model.setFont(model.metrics.fontSize + 1) }
    @objc func smaller(_ s: Any?) { model.setFont(model.metrics.fontSize - 1) }
    @objc func actualSize(_ s: Any?) { model.setFont(12.5) }
    @objc func nextWaiting(_ s: Any?) { model.nextWaiting() }
    @objc func previousPane(_ s: Any?) { model.stepPane(-1) }
    @objc func nextPane(_ s: Any?) { model.stepPane(1) }
    @objc func paneLeft(_ s: Any?) { model.movePane("left") }
    @objc func paneRight(_ s: Any?) { model.movePane("right") }
    @objc func paneUp(_ s: Any?) { model.movePane("up") }
    @objc func paneDown(_ s: Any?) { model.movePane("down") }
    @objc func previousTab(_ s: Any?) { model.stepTab(-1) }
    @objc func nextTab(_ s: Any?) { model.stepTab(1) }
    @objc func accounts(_ s: Any?) { AccountMenu.show(model) }
    @objc func showTab(_ s: NSMenuItem) { if s.tag < model.tabs.count { model.showTab(s.tag) } }

    private static let plyActions: Set<Selector> = [
        #selector(newPane(_:)), #selector(newTab(_:)), #selector(closePane(_:)), #selector(find(_:)),
        #selector(toggleZoom(_:)), #selector(bigger(_:)), #selector(smaller(_:)), #selector(actualSize(_:)),
        #selector(nextWaiting(_:)), #selector(previousPane(_:)), #selector(nextPane(_:)), #selector(paneLeft(_:)),
        #selector(paneRight(_:)), #selector(paneUp(_:)), #selector(paneDown(_:)), #selector(previousTab(_:)),
        #selector(nextTab(_:)), #selector(accounts(_:)), #selector(showTab(_:)),
    ]

    /// The window's chords do nothing while a sheet is open, as an open form takes every key.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let a = item.action, Self.plyActions.contains(a) else { return true }
        guard model != nil, model.sheet == nil, window.attachedSheet == nil else { return false }
        if a == #selector(showTab(_:)) { return item.tag < model.tabs.count }
        if a == #selector(closePane(_:)) || a == #selector(find(_:)) || a == #selector(toggleZoom(_:)) {
            return model.focusedController != nil
        }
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
            item("Close Pane…", #selector(closePane(_:)), "w", [.command, .shift], target: me),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        bar.addItem(menu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(find(_:)), "f", target: me),
        ]))
        bar.addItem(menu("View", [
            item("Zoom Pane", #selector(toggleZoom(_:)), "\r", target: me),
            .separator(),
            item("Bigger Text", #selector(bigger(_:)), "=", target: me),
            item("Smaller Text", #selector(smaller(_:)), "-", target: me),
            item("Actual Size", #selector(actualSize(_:)), "0", target: me),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))
        let tabs = (1...9).map { n in
            let i = item("Tab \(n)", #selector(showTab(_:)), "\(n)", target: me)
            i.tag = n - 1
            return i
        }
        bar.addItem(menu("Pane", [
            item("Next Pane Needing You", #selector(nextWaiting(_:)), "j", target: me),
            .separator(),
            item("Previous Pane", #selector(previousPane(_:)), "[", target: me),
            item("Next Pane", #selector(nextPane(_:)), "]", target: me),
            item("Pane on the Left", #selector(paneLeft(_:)), arrow(NSLeftArrowFunctionKey), target: me),
            item("Pane on the Right", #selector(paneRight(_:)), arrow(NSRightArrowFunctionKey), target: me),
            item("Pane Above", #selector(paneUp(_:)), arrow(NSUpArrowFunctionKey), target: me),
            item("Pane Below", #selector(paneDown(_:)), arrow(NSDownArrowFunctionKey), target: me),
            .separator(),
            item("Previous Tab", #selector(previousTab(_:)), "{", target: me),
            item("Next Tab", #selector(nextTab(_:)), "}", target: me),
        ] + [.separator()] + tabs + [
            .separator(),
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
