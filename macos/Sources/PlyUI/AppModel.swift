import AppKit
import Combine
import PlyKit

enum NewPaneTarget: Identifiable {
    case pane, tab
    var id: Self { self }
}

struct Loaded {
    var settings: Settings
    var workspaceId: UInt64
    var workspacePath: String
    var tabIds: [UInt64]
    var tabNames: [String]
    var tabs: [[PaneID]]
    var focus: [Int]
    var zoomed: [Bool]
    var activeTab: Int
    var panes: [PaneID: Pane]
}

/// The window's state: tabs, panes, focus and the new-pane sheet, kept in step with plyd over C1.
@MainActor
public final class AppModel: ObservableObject {
    let control: ControlClient
    @Published var settings = Settings()
    @Published var palette = PlyKit.Palette(themeFor(Settings()))
    @Published var metrics: Metrics
    @Published var termFonts: TermFonts
    @Published var workspaceId: UInt64?
    @Published var workspacePath = ""
    @Published var tabIds: [UInt64] = []
    @Published var tabNames: [String] = []
    @Published var tabs: [[PaneID]] = []
    @Published var tabFocus: [Int] = []
    @Published var tabZoomed: [Bool] = []
    @Published var infos: [PaneID: Pane] = [:]
    @Published var active = 0
    @Published var focused = 0
    @Published var controllers: [PaneController] = []
    @Published var sheet: NewPaneTarget?
    private(set) var form = NewPaneForm(start: NSHomeDirectory())
    @Published var hoverTab: Int?
    @Published var notice: String?
    @Published var accounts: ClaudeAccounts?
    @Published var codex: CodexAccounts?
    @Published var recents: [(String, UInt64)] = []
    @Published var repos: [String]?
    private var pendingFocus: PaneID?
    private var turnStarted: [PaneID: UInt64] = [:]
    private var saveWork: DispatchWorkItem?
    private var noticeWork: DispatchWorkItem?
    private var scanning = false

    public init(control: ControlClient, fontSize: Float) {
        self.control = control
        let m = Metrics.at(CGFloat(fontSize))
        metrics = m
        termFonts = TermFonts(size: m.fontSize)
    }

    var accentHex: UInt32 { Accent.hex(settings.accent) }
    var zoomed: Bool { tabZoomed.indices.contains(active) && tabZoomed[active] }
    var focusedController: PaneController? { controllers.indices.contains(focused) ? controllers[focused] : nil }
    var allPanes: [Pane] { tabs.flatMap { $0 }.compactMap { infos[$0] } }

    // MARK: plyd

    func background<T>(_ work: @escaping @Sendable () throws -> T, done: @escaping @MainActor (Result<T, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try work() }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(r) } }
        }
    }

    func call(_ c: Call, done: @escaping @MainActor (Result<JSONValue, Error>) -> Void = { _ in }) {
        let control = control
        background({ try control.request(c) }, done: done)
    }

    public func start() {
        let control = control
        control.streamEvents(onConnect: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.reload() } }
        }, onEvent: { [weak self] e in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEvent(e) } }
        })
        loadAccounts()
    }

    nonisolated static func load(_ control: ControlClient) throws -> Loaded {
        let settings = try control.request(.settingsGet, as: Settings.self)
        do {
            _ = try control.request(.themeSet(themeFor(settings)))
        } catch {
            Log.warn("theme.set failed; plyd keeps its palette: \(error)")
        }
        let workspaces = try control.request(.workspaceList, as: [Workspace].self)
        let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
        guard let ws = workspaces.first(where: { $0.path == home }) ?? workspaces.max(by: { $0.openedAt < $1.openedAt }) else {
            throw ControlError.transport("plyd has no workspace")
        }
        let layout = try control.request(.layoutGet(workspaceId: ws.id), as: Layout.self)
        let panes = try control.request(.paneList(workspaceId: ws.id), as: [Pane].self)
        let tabs = layout.tabs.sorted { $0.position < $1.position }
        return Loaded(
            settings: settings, workspaceId: ws.id, workspacePath: ws.path,
            tabIds: tabs.map(\.id), tabNames: tabs.map(\.name), tabs: tabs.map(\.paneIds),
            focus: tabs.map { t in t.focusPaneId.flatMap { t.paneIds.firstIndex(of: $0) } ?? 0 },
            zoomed: tabs.map(\.zoomed),
            activeTab: layout.activeTabId.flatMap { id in tabs.firstIndex { $0.id == id } } ?? 0,
            panes: Dictionary(panes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        )
    }

    private var loadedOnce = false

    func reload() {
        let control = control
        background({ try AppModel.load(control) }) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let l): self.apply(l)
            case .failure(let e):
                Log.error("cannot load ply's tabs: \(e)")
                self.show(notice: "\(e)")
            }
        }
    }

    private func apply(_ l: Loaded) {
        let shown = controllers.map(\.paneId)
        if settings.accent != l.settings.accent || !loadedOnce {
            palette = PlyKit.Palette(themeFor(l.settings))
            for c in controllers { c.restyle() }
        }
        settings = l.settings
        if !loadedOnce { setFont(CGFloat(l.settings.fontSize)) }
        workspaceId = l.workspaceId
        workspacePath = l.workspacePath
        tabIds = l.tabIds
        tabNames = l.tabNames
        tabs = l.tabs
        tabFocus = l.focus
        tabZoomed = l.zoomed
        infos = l.panes
        if !loadedOnce {
            loadedOnce = true
            showTab(l.activeTab)
        } else if let i = tabs.firstIndex(of: shown), !shown.isEmpty {
            active = i
            for (pos, c) in controllers.enumerated() {
                c.position = pos
                c.info = infos[c.paneId]
            }
        } else {
            showTab(min(active, max(tabs.count - 1, 0)))
        }
        if let id = pendingFocus { focusPane(id) }
    }

    func onEvent(_ e: Event) {
        let id: PaneID
        switch e {
        case .paneAdded:
            reload()
            return
        case .paneRemoved(let pid):
            Drops.release(paneId: pid, before: UInt64.max)
            turnStarted[pid] = nil
            reload()
            return
        case let .codexChanged(ev, account):
            let who = codexWho(account)
            let r = ev.panes == 0 ? "" : ev.panes == 1 ? " · 1 Codex pane restarts on it once idle" : " · \(ev.panes) Codex panes restart on it once idle"
            switch ev.outcome {
            case .signedIn, .otherAccount: show(notice: "Signed in to Codex as \(who)\(r)")
            case .unchanged: show(notice: "Still signed in to Codex as \(who)")
            case .failed: show(notice: "The Codex sign-in did not finish; its tab shows why")
            case .cancelled: show(notice: "The Codex sign-in was closed before it finished")
            }
            loadAccounts()
            return
        case let .accountChanged(ev, account):
            let who = claudeWho(account)
            let r = ev.panes == 0 ? "" : ev.panes == 1 ? " · 1 Claude pane restarts on it once idle" : " · \(ev.panes) Claude panes restart on it once idle"
            switch ev.outcome {
            case .signedIn: show(notice: "Signed in to Claude as \(who)\(r)")
            case .otherAccount: show(notice: "Signed in to Claude as \(who), not the account picked\(r)")
            case .unchanged: show(notice: "Still signed in to Claude as \(who)")
            case .failed: show(notice: "The Claude sign-in did not finish; its tab shows why")
            case .cancelled: show(notice: "The Claude sign-in was closed before it finished")
            }
            loadAccounts()
            return
        case .paneStatus(let s):
            let wasRunning = infos[s.paneId]?.status == .running
            if s.status == .running && !wasRunning {
                if let last = turnStarted.updateValue(Drops.stamp(), forKey: s.paneId) {
                    Drops.release(paneId: s.paneId, before: last)
                }
            }
            infos[s.paneId]?.status = s.status
            infos[s.paneId]?.detail = s.detail
            infos[s.paneId]?.exitCode = s.exitCode
            id = s.paneId
        case let .paneProgress(pid, progress):
            infos[pid]?.progress = progress
            id = pid
        case .paneMeta(let m):
            infos[m.paneId]?.modelSeen = m.model
            infos[m.paneId]?.cwd = m.cwd
            infos[m.paneId]?.branch = m.branch
            infos[m.paneId]?.project = m.project
            infos[m.paneId]?.gitWorktree = m.gitWorktree
            infos[m.paneId]?.worktreeSeen = m.worktree ?? infos[m.paneId]?.worktreeSeen
            id = m.paneId
        default:
            return
        }
        for c in controllers where c.paneId == id { c.info = infos[id] }
    }

    func loadAccounts() {
        let control = control
        background({ try control.request(.accountList, as: ClaudeAccounts.self) }) { [weak self] r in
            if case .success(let a) = r { self?.accounts = a }
        }
        background({ try control.request(.codexAccount, as: CodexAccounts.self) }) { [weak self] r in
            if case .success(let a) = r { self?.codex = a }
        }
    }

    func show(notice text: String) {
        notice = text
        noticeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                if self?.notice == text { self?.notice = nil }
            }
        }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    // MARK: tabs and focus

    func showTab(_ idx: Int) {
        let ids = tabs.indices.contains(idx) ? tabs[idx] : []
        var old = Dictionary(controllers.map { ($0.paneId, $0) }, uniquingKeysWith: { a, _ in a })
        active = idx
        controllers = ids.enumerated().map { pos, id in
            let c = old.removeValue(forKey: id) ?? PaneController(paneId: id, model: self)
            c.position = pos
            c.info = infos[id]
            return c
        }
        for gone in old.values { gone.detach() }
        let f = tabFocus.indices.contains(idx) ? tabFocus[idx] : 0
        setFocus(min(f, max(controllers.count - 1, 0)))
    }

    func setFocus(_ idx: Int) {
        focused = idx
        if tabFocus.indices.contains(active) { tabFocus[active] = idx }
        saveLayoutSoon()
        for (i, c) in controllers.enumerated() { c.setFocused(i == idx) }
    }

    func focusPane(_ id: PaneID) {
        guard let t = tabs.firstIndex(where: { $0.contains(id) }), let i = tabs[t].firstIndex(of: id) else {
            pendingFocus = id
            return
        }
        pendingFocus = nil
        if t != active || controllers.count != tabs[t].count { showTab(t) }
        setFocus(i)
    }

    func stepTab(_ by: Int) {
        let n = tabs.count
        if n > 0 { showTab(((active + by) % n + n) % n) }
    }

    func stepPane(_ by: Int) {
        let n = controllers.count
        if n > 0 { setFocus(((focused + by) % n + n) % n) }
    }

    /// Ruling R58: columns move left and right only; the four quadrants within the row and the column; no wrap.
    func movePane(_ dir: String) {
        let i = focused, n = controllers.count
        let next: Int? = switch (n, dir) {
        case (4, "left") where i % 2 == 1: i - 1
        case (4, "right") where i % 2 == 0: i + 1
        case (4, "up") where i >= 2: i - 2
        case (4, "down") where i < 2: i + 2
        case (2...3, "left") where i > 0: i - 1
        case (2...3, "right") where i + 1 < n: i + 1
        default: nil
        }
        if let next { setFocus(next) }
    }

    func nextWaiting() {
        let order = tabs.enumerated().flatMap { t, ids in ids.indices.map { (t, $0) } }
        guard !order.isEmpty else { return }
        let here = order.firstIndex { $0 == (active, focused) } ?? 0
        for k in 1...order.count {
            let (t, i) = order[(here + k) % order.count]
            if infos[tabs[t][i]]?.needsYou == true {
                if t != active { showTab(t) }
                setFocus(i)
                return
            }
        }
    }

    func toggleZoom() {
        if tabZoomed.indices.contains(active) { tabZoomed[active].toggle() }
        saveLayoutSoon()
    }

    func setFont(_ size: CGFloat) {
        let s = min(max(size, 9.5), 24.5)
        metrics = Metrics.at(s)
        termFonts = TermFonts(size: s)
        for c in controllers { c.restyle() }
    }

    func layoutNow() -> Layout {
        let n = min(tabs.count, tabIds.count)
        let ts = (0..<n).map { i in
            Tab(id: tabIds[i], name: tabNames.indices.contains(i) ? tabNames[i] : "", position: UInt32(i), paneIds: tabs[i],
                focusPaneId: tabFocus.indices.contains(i) && tabs[i].indices.contains(tabFocus[i]) ? tabs[i][tabFocus[i]] : nil,
                zoomed: tabZoomed.indices.contains(i) && tabZoomed[i])
        }
        return Layout(tabs: ts, activeTabId: tabIds.indices.contains(active) ? tabIds[active] : nil)
    }

    func saveLayoutSoon() {
        guard let ws = workspaceId else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.call(.layoutSave(workspaceId: ws, layout: self.layoutNow())) { r in
                    if case .failure(let e) = r { Log.warn("layout.save failed: \(e)") }
                }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: sheets

    func closeSheet() {
        sheet = nil
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.focusedController?.takeKeyboard() }
        }
    }

    func openNewPane(_ target: NewPaneTarget) {
        if target == .pane, controllers.count >= maxPanesPerTab {
            show(notice: "This tab has 4 panes — ⌘T opens a new tab")
            return
        }
        loadRecents()
        scanReposOnce()
        form = NewPaneForm(start: startDir)
        sheet = controllers.isEmpty ? .tab : target
    }

    func closeFocused() {
        guard let c = focusedController else { return }
        let status = infos[c.paneId]?.status
        if status == .exited || status == .lost {
            closePane(c.paneId, kill: false)
            return
        }
        guard let window = c.term.window else { return }
        let p = infos[c.paneId]
        let cli = p.map { cliName($0.cli) } ?? "It"
        let a = NSAlert()
        a.messageText = "Close pane \(focused + 1) · \(p?.project ?? p.map { cliName($0.cli) } ?? "pane \(c.paneId)")?"
        a.informativeText = "\(cli) is still running in \(p.map { Directories.tilde($0.cwd) } ?? "its directory"). Closing stops it."
        a.addButton(withTitle: "Close and Stop").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        let id = c.paneId
        a.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                if r == .alertFirstButtonReturn, self.infos[id] != nil { self.closePane(id, kill: true) }
                self.focusedController?.takeKeyboard()
            }
        }
    }

    func closePane(_ id: PaneID, kill: Bool) {
        call(.paneClose(paneId: id, kill: kill)) { [weak self] r in
            if case .failure(let e) = r {
                Log.warn("pane.close failed for pane \(id): \(e)")
                self?.show(notice: "Closing the pane failed: \(e)")
            }
        }
    }

    /// The folder a new pane starts in: the focused pane's, else the workspace's, else home.
    var startDir: String {
        if let c = focusedController, let cwd = infos[c.paneId]?.cwd, cwd.hasPrefix("/") { return cwd }
        if !workspacePath.isEmpty { return workspacePath }
        return NSHomeDirectory()
    }

    func createPane(target: NewPaneTarget, cli: Cli, cwd: String, worktree: String?, prompt: String?, done: @escaping @MainActor (String?) -> Void) {
        guard let ws = workspaceId else { return done("plyd is not loaded yet") }
        let tab: UInt64? = target == .pane && tabIds.indices.contains(active) ? tabIds[active] : nil
        let call = Call.paneCreate(workspaceId: ws, tabId: tab, cli: cli, cwd: cwd, worktree: worktree.map { WorktreeOption(name: $0) }, prompt: prompt)
        let control = control
        background({ try control.request(call, as: Pane.self) }) { [weak self] r in
            switch r {
            case .success(let p):
                done(nil)
                self?.pendingFocus = p.id
                self?.closeSheet()
                self?.reload()
            case .failure(let e):
                done("\(e)")
            }
        }
    }

    func loadRecents() {
        guard let ws = workspaceId else { return }
        let open = allPanes.map { ($0.cwd, $0.lastActivityAt ?? $0.createdAt) }
        let control = control
        background({ try control.request(.sessionList(workspaceId: ws, includeClosed: true), as: [Session].self) }) { [weak self] r in
            var seen = Set<String>()
            var out: [(String, UInt64)] = []
            let sessions = (try? r.get()) ?? []
            let stored = sessions.sorted { ($0.lastActivityAt ?? $0.createdAt) > ($1.lastActivityAt ?? $1.createdAt) }.map { ($0.cwd, $0.lastActivityAt ?? $0.createdAt) }
            for (dir, t) in open + stored where !seen.contains(dir) {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
                seen.insert(dir)
                out.append((dir, t))
                if out.count >= 50 { break }
            }
            self?.recents = out
        }
    }

    func scanReposOnce() {
        if repos != nil || scanning { return }
        scanning = true
        background({ Directories.scanRepos() }) { [weak self] r in
            self?.scanning = false
            self?.repos = (try? r.get()) ?? []
        }
    }

    // MARK: accounts

    /// `account.switch` with an account, or a fresh `claude auth login` without one; `codex.sign_in` for Codex.
    func runAccount(_ call: Call, cli: String) {
        let control = control
        background({ try control.request(call, as: Pane.self) }) { [weak self] r in
            switch r {
            case .success(let p):
                self?.focusPane(p.id)
                self?.reload()
                self?.loadAccounts()
            case .failure(let e):
                Log.warn("switching the \(cli) account failed: \(e)")
                self?.show(notice: "Switching the \(cli) account failed: \(e)")
            }
        }
    }
}

func cliName(_ cli: Cli) -> String {
    switch cli {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .shell: "Shell"
    }
}

/// "Max · personal" or "Team · org"; "claude.ai" stands in for an unknown plan.
func claudeKind(_ a: ClaudeAccount) -> String {
    let plan = a.plan ?? ""
    let names = ["free": "Free", "pro": "Pro", "max": "Max", "team": "Team", "enterprise": "Enterprise", "": "claude.ai"]
    let name = names[plan] ?? plan
    if plan == "team" || plan == "enterprise", let org = a.orgName { return "\(name) · \(org)" }
    return "\(name) · personal"
}

func claudeWho(_ a: ClaudeAccount?) -> String {
    guard let a else { return "another account" }
    return "\(a.email) · \(claudeKind(a))"
}

/// Codex's plan as its sign-in names it, in words.
func codexPlan(_ plan: String) -> String {
    let names = ["free": "Free", "plus": "Plus", "pro": "Pro", "team": "Team", "business": "Business", "enterprise": "Enterprise", "edu": "Edu"]
    if let n = names[plan] { return n }
    let words = plan.replacingOccurrences(of: "_", with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}

func codexWho(_ a: CodexAccount?) -> String {
    guard let a else { return "another account" }
    if a.apiKey { return "API key" }
    switch (a.email, a.plan) {
    case let (e?, p?): return "\(e) · \(codexPlan(p))"
    case let (e?, nil): return e
    case let (nil, p?): return codexPlan(p)
    default: return "ChatGPT"
    }
}
