import AppKit
import PlyKit

private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, note: String? = nil, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let note {
            if #available(macOS 14.4, *) { subtitle = note } else { toolTip = note }
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func fire() { run() }
}

/// ⌘⇧A and the account chips: who each CLI is signed in as, switching Claude accounts and signing in again.
@MainActor
enum AccountMenu {
    static func show(_ model: AppModel) {
        guard model.accounts != nil || model.codex != nil else {
            model.show(notice: "The account switch needs claude auth status or Codex's sign-in, which plyd could not read")
            return
        }
        guard let w = NSApp.mainWindow, let v = w.contentView else { return }
        let menu = build(model)
        let bar = w.frame.height - w.contentLayoutRect.height
        let x = max(v.bounds.width - menu.size.width - 8, 8)
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: v.isFlipped ? bar + 2 : v.bounds.height - bar - 2), in: v)
    }

    private static func current(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.state = .on
        i.isEnabled = false
        return i
    }

    private static func goTo(_ model: AppModel, cli: String, pane: PaneID) -> NSMenuItem {
        let tab = (model.tabs.firstIndex { $0.contains(pane) } ?? 0) + 1
        return ActionItem("Go to the \(cli) Sign-in", note: "tab \(tab) · the \(cli) account switch waits for the browser") {
            model.focusPane(pane)
        }
    }

    static func build(_ model: AppModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let a = model.accounts {
            menu.addItem(.sectionHeader(title: "Claude"))
            if let id = a.signingIn {
                menu.addItem(goTo(model, cli: "Claude", pane: id))
            } else {
                if let cur = a.current { menu.addItem(current(claudeWho(cur))) }
                for k in a.known where !(a.current.map { $0.email == k.email && $0.orgId == k.orgId } ?? false) {
                    menu.addItem(ActionItem("Switch to \(k.email)", note: "\(claudeKind(k)) · signs in, then Claude panes restart on it") {
                        guard let ws = model.workspaceId else { return }
                        model.runAccount(.accountSwitch(workspaceId: ws, account: k), cli: "Claude")
                    })
                }
                menu.addItem(ActionItem("Sign In to Another Claude Account…", note: "claude auth login in a new tab") {
                    guard let ws = model.workspaceId else { return }
                    model.runAccount(.accountSwitch(workspaceId: ws, account: nil), cli: "Claude")
                })
            }
        }
        if let c = model.codex {
            if model.accounts != nil { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: "Codex"))
            if let id = c.signingIn {
                menu.addItem(goTo(model, cli: "Codex", pane: id))
            } else {
                if let cur = c.current { menu.addItem(current(codexWho(cur))) }
                menu.addItem(ActionItem("Sign In to Another Codex Account…", note: "codex login in a new tab") {
                    guard let ws = model.workspaceId else { return }
                    model.runAccount(.codexSignIn(workspaceId: ws), cli: "Codex")
                })
            }
        }
        return menu
    }
}
