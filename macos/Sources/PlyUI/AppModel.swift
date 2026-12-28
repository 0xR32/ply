import AppKit
import Combine
import PlyKit

struct Loaded {
    var settings: Settings
    var workspaceId: UInt64
    var workspacePath: String
    /// The tabs as plyd has them, in order; the fields below are the same by tab.
    var layout: [Tab]
    var tabIds: [UInt64]
    var tabNames: [String]
    var tabs: [[PaneID]]
    var focus: [Int]
    var zoomed: [Bool]
    var activeTab: Int
    var panes: [PaneID: Pane]
}

/// A tab's panes on screen: the current tab's, or those of a tab just left while they slide away.
struct Stage: Identifiable {
    let id: UInt64
    var controllers: [PaneController]
    var zoomed: Int?
    /// Where the panes slide in from; nil when they just appear.
    var entry: CGSize?
    /// Where the panes go; nil for the current tab.
    var exit: CGSize?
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
    /// The new-pane form, in the place the pane will have.
    @Published var form: NewPaneForm?
    /// The first prompt of a form left without starting or cancelling it.
    var unsent = ""
    /// Every pane is shown at once.
    @Published var overview = false
    /// The question answered without leaving the pane.
    @Published var card: Card?
    /// Panes closed on screen that can still come back, the newest last.
    @Published var closings: [Closing] = []
    /// Panes whose close is on its way to plyd.
    var closed: Set<PaneID> = []
    @Published var round = Round()
    /// When each pane came to its status, in Unix seconds.
    var since: [PaneID: UInt64] = [:]
    /// When each pane last came to need the user, to tell a key meant for it from one meant for what stood there before.
    var askedAt: [PaneID: Date] = [:]
    /// The question of each pane folded away or answered, by its count in `asked`.
    var settled: [PaneID: Int] = [:]
    /// When another screen came up last, and whether a card is about to show.
    var moved = Date.distantPast
    var raising = false
    /// What each pane showed when the user stopped reading it.
    var marks: [PaneID: Mark] = [:]
    private var pictures: [PaneID: Pictures] = [:]
    /// Panes read without being on screen.
    var peeks: [PaneID: DataConnection] = [:]
    var previews: [PaneID: TerminalView] = [:]
    @Published var titles: [PaneID: String] = [:]
    /// Where the asking panes' cells are in the bar, for the card to come out of.
    var cellAt: [PaneID: CGFloat] = [:]
    /// The room for a screen of panes, as last laid out.
    var gridSize = CGSize.zero
    private weak var reader: PaneController?
    /// Panes whose turn ended while the user was elsewhere, until they are focused.
    @Published private(set) var unread: Set<PaneID> = []
    /// How often each pane came to need the user; the bar's cell pulses when it grows.
    @Published var asked: [PaneID: Int] = [:]
    /// ⌘ is held down, so every place shows its key.
    @Published private(set) var hints = false
    /// The folder whose pane the next digit picks.
    @Published private(set) var pending: Int?
    @Published private var leaving: [Stage] = []
    /// The window has the keyboard, so the focused pane is being read.
    var watching = false { didSet { settleReading() } }
    @Published var notice: String?
    @Published private(set) var restarting = false
    @Published var accounts: ClaudeAccounts?
    @Published var codex: CodexAccounts?
    @Published var recents: [(String, UInt64)] = []
    @Published var repos: [String]?
    var pendingFocus: PaneID?
    private var turnStarted: [PaneID: UInt64] = [:]
    private var saveWork: DispatchWorkItem?
    private var noticeWork: DispatchWorkItem?
    private var scanning = false
    private var shownTab: UInt64?
    /// Panes are moving to their folders' screens, so `tabs` is out of date.
    private var placing = false
    private var entry: CGSize?
    /// The folder each pane stands in; it changes only through `followed`, so that an agent's `cd` moves nothing in the middle of a turn.
    private(set) var homes: [PaneID: Home] = [:]
    /// The tab last shown of each folder.
    private var lastScreen: [String: UInt64] = [:]
    private var hintWork: DispatchWorkItem?
    private var pendingWork: DispatchWorkItem?
    private var followWork: DispatchWorkItem?
    /// The panes whose folder the user changed last, not their agent.
    private var sent: Set<PaneID> = []
    private var leavingWork: DispatchWorkItem?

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
    var bar: [Folder] { folders(tabs: tabs, homes: tabs.map { $0.lazy.compactMap { self.homes[$0] }.first }, infos: infos) }
    var stages: [Stage] {
        guard let id = shownTab, !controllers.isEmpty else { return leaving }
        return leaving + [Stage(id: id, controllers: controllers, zoomed: zoomed ? focused : nil, entry: entry)]
    }

    func cell(_ id: PaneID) -> CellState {
        infos[id].map { CellState($0, unread: unread.contains(id)) } ?? .ended
    }

    /// "3.2 ledger · fx-audit, Finished", for tooltips, menus and VoiceOver.
    func describe(_ id: PaneID) -> String {
        guard let p = infos[id] else { return "" }
        let name = [p.project, p.branch].compactMap { $0 }.joined(separator: " · ")
        return "\(bar.address(of: id)?.text ?? "") \(name.isEmpty ? p.title : name), \(p.chip(unread: unread.contains(id), accent: accentHex).label)"
    }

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
            layout: tabs, tabIds: tabs.map(\.id), tabNames: tabs.map(\.name), tabs: tabs.map(\.paneIds),
            focus: tabs.map { t in t.focusPaneId.flatMap { t.paneIds.firstIndex(of: $0) } ?? 0 },
            zoomed: tabs.map(\.zoomed),
            activeTab: layout.activeTabId.flatMap { id in tabs.firstIndex { $0.id == id } } ?? 0,
            panes: Dictionary(panes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        )
    }

    private var loadedOnce = false

    func reload() {
        let control = control
        background({ try AppModel.load(control) }) { [weak self] r in self?.loaded(r) }
    }

    private func loaded(_ r: Result<Loaded, Error>, placed: Bool = false) {
        switch r {
        case .success(let l): apply(l, placed: placed)
        case .failure(let e):
            Log.error("cannot load ply's tabs: \(e)")
            show(notice: "\(e)")
        }
    }

    /// Shows what plyd has, after moving every pane to its folder's screens; `placed` when that was just tried.
    private func apply(_ l: Loaded, placed: Bool = false) {
        homes = homes.filter { l.panes[$0.key] != nil }
        settleHomes(l.layout, l.panes)
        if !placed, !placing, let tabs = regrouped(l.layout, homes: homes, limit: maxPanesPerTab) { return place(tabs, l) }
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
        let before = infos
        infos = l.panes
        for (id, p) in infos {
            guard let was = before[id] else { continue }
            noteFolder(was, now: p.cwd)
            note(p, was: was.status, at: UInt64(Date().timeIntervalSince1970))
        }
        unread.formIntersection(infos.keys)
        closed.formIntersection(infos.keys)
        sent.formIntersection(infos.keys)
        closings.removeAll { infos[$0.id] == nil }
        let hidden = closed.union(closings.map(\.id))
        tabs = tabs.map { $0.filter { !hidden.contains($0) } }
        if let id = pendingFocus, infos[id] != nil { dropForm() }
        if !loadedOnce {
            loadedOnce = true
            showTab(pendingFocus.flatMap { id in tabs.firstIndex { $0.contains(id) } } ?? l.activeTab)
        } else if let i = tabs.firstIndex(of: shown), !shown.isEmpty {
            active = i
            shownTab = tabIds[i]
            for (pos, c) in controllers.enumerated() {
                c.position = pos
                c.info = infos[c.paneId]
            }
        } else {
            showTab(shownTab.flatMap { tabIds.firstIndex(of: $0) } ?? min(active, max(tabs.count - 1, 0)))
        }
        if let id = pendingFocus { focusPane(id) }
        settleCard()
        followSoon()
    }

    /// Moves the panes that changed folders to their folder's screens, once no key names a place.
    private func followSoon(after delay: Double = 0.5) {
        followWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.placing || self.pending != nil || self.overview || self.form != nil { return self.followSoon() }
                guard let homes = followed(self.layoutNow().tabs, homes: self.homes, infos: self.infos, shown: self.active, sent: self.sent, limit: maxPanesPerTab) else { return }
                self.homes = homes
                self.reload()
            }
        }
        followWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func noteFolder(_ was: Pane, now cwd: String) {
        if was.isSent(to: cwd) { sent.insert(was.id) } else if was.cwd != cwd { sent.remove(was.id) }
    }

    /// The images of a pane's prompts, kept while another tab is shown.
    func pictures(of id: PaneID) -> Pictures {
        if let p = pictures[id] { return p }
        let p = Pictures { [control] label in
            try control.request(.paneImage(paneId: id, number: label.number, prompt: label.prompt), as: ImageFile.self).path
        }
        pictures[id] = p
        return p
    }

    /// Has plyd store `tabs`, which `l` holds in another arrangement, and shows them; the focus follows its pane.
    private func place(_ tabs: [Tab], _ l: Loaded) {
        placing = true
        let front = loadedOnce ? focusedController?.paneId : l.tabs[safe: l.activeTab]?[safe: l.focus[l.activeTab]]
        func tab(of id: PaneID, _ tabs: [Tab]) -> Int? { tabs.firstIndex { $0.paneIds.contains(id) } }
        if let front, pendingFocus == nil, tab(of: front, l.layout) != tab(of: front, tabs) { pendingFocus = front }
        let control = control
        background({
            do {
                _ = try control.request(.layoutSave(workspaceId: l.workspaceId, layout: Layout(tabs: tabs, activeTabId: l.tabIds[safe: l.activeTab])))
            } catch {
                Log.warn("the panes stay where they are: \(error)")
            }
            return try AppModel.load(control)
        }) { [weak self] r in
            self?.placing = false
            self?.loaded(r, placed: true)
        }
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
            since[pid] = nil
            marks[pid] = nil
            pictures[pid] = nil
            round.forget(pid)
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
            let was = infos[s.paneId]?.status
            if s.status == .running && was != .running {
                if let last = turnStarted.updateValue(Drops.stamp(), forKey: s.paneId) {
                    Drops.release(paneId: s.paneId, before: last)
                }
            }
            infos[s.paneId]?.status = s.status
            infos[s.paneId]?.detail = s.detail
            infos[s.paneId]?.exitCode = s.exitCode
            if let was, let p = infos[s.paneId] { note(p, was: was, at: s.at) }
            settleCard()
            followSoon()
            id = s.paneId
        case let .paneProgress(pid, progress):
            infos[pid]?.progress = progress
            id = pid
        case .paneMeta(let m):
            // It overtook the answer that names its pane.
            guard let was = infos[m.paneId] else { return reload() }
            noteFolder(was, now: m.cwd)
            infos[m.paneId]?.modelSeen = m.model
            infos[m.paneId]?.cwd = m.cwd
            infos[m.paneId]?.branch = m.branch
            infos[m.paneId]?.project = m.project
            infos[m.paneId]?.gitWorktree = m.gitWorktree
            infos[m.paneId]?.worktreeSeen = m.worktree ?? infos[m.paneId]?.worktreeSeen
            let tabs = layoutNow().tabs
            if settleHomes(tabs, infos), regrouped(tabs, homes: homes, limit: maxPanesPerTab) != nil { reload() }
            followSoon(after: sent.contains(m.paneId) ? 0.1 : 0.5)
            id = m.paneId
        default:
            return
        }
        for c in controllers where c.paneId == id { c.info = infos[id] }
    }

    /// Notes the folder of each pane plyd knows it of now; answers whether there was a new one.
    @discardableResult
    private func settleHomes(_ tabs: [Tab], _ infos: [PaneID: Pane]) -> Bool {
        let before = homes.count
        for t in tabs {
            for id in t.paneIds where homes[id] == nil { homes[id] = infos[id].flatMap { home(of: $0, on: t.name) } }
        }
        return homes.count != before
    }

    private func note(_ p: Pane, was: PaneStatus, at: UInt64) {
        if p.status != was { since[p.id] = at }
        let reading = watching && focusedController?.paneId == p.id
        if turnEnded(p.cli, from: was, to: p.status), !reading {
            unread.insert(p.id)
        } else if p.status != .idle {
            unread.remove(p.id)
        }
        if p.needsYou, was != .waitingPermission, was != .waitingInput {
            asked[p.id, default: 0] += 1
            askedAt[p.id] = Date()
        }
    }

    /// Notes which pane the user reads now: it is no longer unread, and the one they left gets its mark.
    private func settleReading() {
        let now = watching ? focusedController : nil
        if let id = now?.paneId, unread.contains(id) { unread.remove(id) }
        guard now !== reader else { return }
        reader?.stoppedReading()
        reader = now
        now?.startedReading()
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

    /// Shows a tab; the panes slide in from the side it lies on while the old ones slide out, and the keyboard moves at once.
    func showTab(_ idx: Int) {
        let ids = tabs.indices.contains(idx) ? tabs[idx] : []
        let tab = tabIds.indices.contains(idx) ? tabIds[idx] : nil
        let bar = self.bar
        let side = shownTab.flatMap { tabIds.firstIndex(of: $0) }.flatMap { bar.side(from: $0, to: idx) }
        let held = Dictionary((controllers + leaving.flatMap(\.controllers)).map { ($0.paneId, $0) }, uniquingKeysWith: { a, _ in a })
        let next = ids.enumerated().map { pos, id in
            let c = held[id] ?? PaneController(paneId: id, model: self, conn: peeks.removeValue(forKey: id))
            c.position = pos
            c.info = infos[id]
            return c
        }
        leaving.removeAll { $0.id == tab }
        if let side, let old = shownTab, !controllers.isEmpty {
            for c in controllers { c.setFocused(false) }
            leaving.append(Stage(id: old, controllers: controllers, zoomed: zoomed ? focused : nil, exit: side.offset(-1)))
        }
        entry = side?.offset(1)
        active = idx
        if shownTab != tab { moved = Date() }
        shownTab = tab
        controllers = next
        let kept = Set(ids + leaving.flatMap { $0.controllers.map(\.paneId) })
        for (id, c) in held where !kept.contains(id) { c.detach() }
        if let tab, let f = bar.index(ofTab: idx) { lastScreen[bar[f].name] = tab }
        if !leaving.isEmpty { dropLeavingSoon() }
        let f = tabFocus.indices.contains(idx) ? tabFocus[idx] : 0
        hideOverview()
        setFocus(min(f, max(controllers.count - 1, 0)))
        followSoon()
    }

    private func dropLeavingSoon() {
        leavingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let old = self.leaving.flatMap(\.controllers)
                self.leaving = []
                for c in old { c.detach() }
            }
        }
        leavingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.slide + 0.15, execute: work)
    }

    /// Shows folder `i` at the screen last used there.
    func goFolder(_ i: Int) {
        let bar = self.bar
        guard bar.indices.contains(i) else { return }
        leaveForm()
        round.leave()
        let last = lastScreen[bar[i].name].flatMap { tabIds.firstIndex(of: $0) }
        let tab = last.flatMap { bar[i].screens.contains($0) ? $0 : nil } ?? bar[i].screens[0]
        if tab != active { showTab(tab) } else { hideOverview() }
    }

    /// ⌘ with a digit: the folder, then with ⌘ still down the pane in it. The overview takes the digits without ⌘ and stays until it knows the pane; the form takes them for its folders.
    func digit(_ n: Int, chord: Bool) {
        if let form { return form.pick(n - 1) }
        let bar = self.bar
        if let f = pending {
            setPending(nil)
            if bar.indices.contains(f), bar[f].ids.indices.contains(n - 1) { focusPane(bar[f].ids[n - 1]) }
            return
        }
        guard bar.indices.contains(n - 1) else { return }
        if overview {
            if bar[n - 1].ids.count == 1 { goFolder(n - 1) } else { setPending(n - 1) { $0.goFolder(n - 1) } }
            return
        }
        goFolder(n - 1)
        if chord, bar[n - 1].ids.count > 1 { setPending(n - 1) }
    }

    func setPending(_ f: Int?, then: @escaping @MainActor (AppModel) -> Void = { _ in }) {
        pendingWork?.cancel()
        if pending != f { pending = f }
        guard f != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                then(self)
            }
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    /// ⌘ went down or up; the keys show only once it is held, so that quick chords do not flash them.
    func command(_ down: Bool) {
        hintWork?.cancel()
        guard down else {
            if hints { hints = false }
            if !overview { setPending(nil) }
            return
        }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hints = true } }
        hintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func setFocus(_ idx: Int) {
        focused = idx
        if tabFocus.indices.contains(active) { tabFocus[active] = idx }
        saveLayoutSoon()
        for (i, c) in controllers.enumerated() { c.setFocused(i == idx) }
        settleReading()
        settleCard()
    }

    /// Goes to a pane; by hand it ends a round of ⌘J.
    func focusPane(_ id: PaneID, byHand: Bool = true) {
        leaveForm()
        if byHand { round.leave() }
        guard let t = tabs.firstIndex(where: { $0.contains(id) }), let i = tabs[t].firstIndex(of: id) else {
            pendingFocus = id
            return
        }
        pendingFocus = nil
        if t != active || controllers.count != tabs[t].count { showTab(t) } else { hideOverview() }
        setFocus(i)
    }

    func stepTab(_ by: Int) {
        let bar = self.bar
        guard let f = bar.index(ofTab: active) else { return }
        goFolder(((f + by) % bar.count + bar.count) % bar.count)
    }

    func stepPane(_ by: Int) {
        let n = controllers.count
        if n > 0 { setFocus(((focused + by) % n + n) % n) }
    }

    /// To the pane beside, else up or down to the folder's next screen.
    func movePane(_ dir: Direction) {
        if let next = neighbour(of: focused, count: controllers.count, dir, grown: zoomed) {
            setFocus(next)
        } else if let tab = bar.screen(dir, of: active) {
            showTab(tab)
        }
    }

    func toggleZoom() {
        guard controllers.count > 1, tabZoomed.indices.contains(active) else { return }
        tabZoomed[active].toggle()
        saveLayoutSoon()
        settleCard()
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
                if self.placing { return self.saveLayoutSoon() }
                self.call(.layoutSave(workspaceId: ws, layout: self.layoutNow())) { r in
                    if case .failure(let e) = r { Log.warn("layout.save failed: \(e)") }
                }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: the new-pane form's folders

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
            self?.form?.offer(self?.offered ?? [])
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

    // MARK: updates and accounts

    /// ⌘R: every pane behind its CLI's installed version restarts on it in place, once at rest.
    func updatePanes() {
        let control = control
        background({ try control.request(.paneUpdate, as: Updating.self) }) { [weak self] r in
            switch r {
            case .success(let u): self?.show(notice: u.summary)
            case .failure(ControlError.refused(let e)) where e.code == .unknownMethod:
                self?.show(notice: "⌘R works once you press Restart plyd, at the top right")
            case .failure(let e):
                Log.warn("updating the panes failed: \(e)")
                self?.show(notice: "Updating the panes failed: \(e)")
            }
        }
    }

    /// Restarts plyd, after asking when that stops something.
    func restartPlyd() {
        guard !restarting else { return }
        guard let stops = restartStops(allPanes) else { return restart() }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        let ask = NSAlert()
        ask.messageText = "Restart plyd?"
        ask.informativeText = stops
        ask.addButton(withTitle: "Restart")
        ask.addButton(withTitle: "Cancel")
        ask.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.restart() }
        }
    }

    private func restart() {
        restarting = true
        background({ try Launcher.restartPlyd() }) { [weak self] r in
            self?.restarting = false
            guard case .failure(let e) = r else { return }
            Log.warn("restarting plyd failed: \(e)")
            self?.show(notice: "plyd did not restart: \(e)")
        }
    }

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

private extension Direction {
    /// A slide's length toward this side, or away from it with a negative sign.
    func offset(_ sign: CGFloat) -> CGSize {
        let d = Motion.reduced ? 0 : Motion.distance * sign
        return switch self {
        case .left: CGSize(width: -d, height: 0)
        case .right: CGSize(width: d, height: 0)
        case .up: CGSize(width: 0, height: -d)
        case .down: CGSize(width: 0, height: d)
        }
    }
}
