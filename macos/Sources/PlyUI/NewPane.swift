import AppKit
import PlyKit
import SwiftUI

/// What the new-pane form holds while it is open.
@MainActor
final class NewPaneForm: ObservableObject {
    enum Target { case here, screen }

    /// On the current screen, or on a screen of its own.
    let target: Target
    /// The tab to return to when nothing opens.
    let back: UInt64?
    let start: String
    @Published var cli: Cli
    @Published var places: [Place]
    @Published var dir: String
    /// Any folder is searched or typed instead of picked.
    @Published var other = false
    @Published var worktree = false
    @Published var name = ""
    @Published var prompt: String
    @Published var listOpen = true
    @Published var highlight = 0
    @Published var error: String?
    @Published var pending = false

    static let offers = 7

    init(target: Target, back: UInt64?, start: String, cli: Cli, places: [Place], prompt: String) {
        (self.target, self.back, self.start, self.cli, self.places, self.prompt) = (target, back, start, cli, places, prompt)
        dir = Directories.tilde(start)
    }

    var path: String { Directories.expand(dir.trimmingCharacters(in: .whitespaces)) }

    func pick(_ i: Int) {
        guard let p = places[safe: i] else { return }
        dir = Directories.tilde(p.path)
        other = false
        error = nil
    }

    func nextAgent() { cli = cli == .claude ? .codex : cli == .codex ? .shell : .claude }

    /// Recent folders came; they only fill the free places, so no digit changes its folder.
    func offer(_ found: [Place]) {
        places += found.filter { p in !places.contains { $0.path == p.path } }.prefix(max(Self.offers - places.count, 0))
    }
}

extension AppModel {
    /// The folder a new pane starts in: the focused pane's, else the workspace's, else home.
    var startDir: String {
        if let cwd = here.flatMap({ infos[$0]?.cwd }), cwd.hasPrefix("/") { return cwd }
        return workspacePath.isEmpty ? NSHomeDirectory() : workspacePath
    }

    var offered: [Place] {
        places(bar, infos: infos, here: bar.index(ofTab: active), start: startDir, recents: recents.map(\.0), limit: NewPaneForm.offers)
    }

    /// Opens the form where the pane will be: on this screen, else on the folder's next one with room, else on a new screen.
    func openForm(_ target: NewPaneForm.Target) {
        if let form { return form.nextAgent() }
        loadRecents()
        scanReposOnce()
        let start = startDir, offers = offered, bar = self.bar
        let cli: Cli = here.flatMap { infos[$0]?.cli } == .codex ? .codex : .claude
        let room = target == .here ? bar.room(from: active, limit: maxPanesPerTab) { $0.count } : nil
        let back = room.flatMap { $0 == active ? nil : tabIds[active] }
        hideOverview()
        if let room, room != active { showTab(room) }
        for c in controllers where room != nil {
            _ = connection(of: c.paneId)
            c.term.held = true
        }
        form = NewPaneForm(target: room == nil ? .screen : .here, back: back, start: start, cli: cli, places: offers, prompt: unsent)
        unsent = ""
        settleCard()
    }

    /// Takes the form away; the panes beside it get their room back.
    func dropForm() {
        guard form != nil else { return }
        form = nil
        for c in controllers { c.term.held = false }
    }

    /// The user went elsewhere; the next form starts with what they had typed.
    func leaveForm() {
        guard let f = form else { return }
        unsent = f.pending ? "" : f.prompt
        dropForm()
    }

    func cancelForm() {
        guard let f = form else { return }
        dropForm()
        if let back = f.back.flatMap({ tabIds.firstIndex(of: $0) }) { showTab(back) }
        settleCard()
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.focusedController?.takeKeyboard() } }
    }

    /// The folder of the bar the form's pane goes to, and its screen when it joins one.
    private func place(of f: NewPaneForm) -> (folder: Int?, tab: Int?) {
        let bar = self.bar, name = f.places.first { $0.path == f.path }?.name
        guard let i = bar.firstIndex(where: { $0.name == name }) else { return (nil, nil) }
        let from = bar[i].screens.contains(active) ? active : bar[i].screens[0]
        return (i, f.target == .here ? bar.room(from: from, limit: maxPanesPerTab) { $0.count } : nil)
    }

    /// The address the form's pane will have.
    func address(of f: NewPaneForm) -> Address? {
        let bar = self.bar, to = place(of: f)
        if let tab = to.tab { return bar.next(inTab: tab) }
        guard let i = to.folder else { return bar.next(newAt: f.path) }
        return Address(folder: i + 1, pane: bar[i].ids.count + 1)
    }

    func startForm() {
        guard let f = form, !f.pending else { return }
        let cwd = f.path, prompt = f.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cwd.hasPrefix("/") else {
            f.error = "The folder must start with / or ~"
            return
        }
        var worktree: String?
        if f.cli == .claude, f.worktree {
            let typed = f.name.trimmingCharacters(in: .whitespaces)
            worktree = typed.isEmpty ? Self.worktree(for: prompt) : typed
        }
        f.error = nil
        f.pending = true
        createPane(tab: place(of: f).tab.map { tabIds[$0] }, cli: f.cli, cwd: cwd, worktree: worktree, prompt: f.cli != .shell && !prompt.isEmpty ? prompt : nil) {
            f.pending = false
            f.error = $0
        }
    }

    static func worktree(for prompt: String) -> String {
        let t = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return worktreeName(prompt: prompt, at: String(format: "%02d%02d", t.hour ?? 0, t.minute ?? 0))
    }

    /// Opens a pane in `tab`, or in a new one; a closed pane whose place it needs is closed for good first.
    private func createPane(tab: UInt64?, cli: Cli, cwd: String, worktree: String?, prompt: String?, failed: @escaping @MainActor (String) -> Void) {
        guard let ws = workspaceId else { return failed("plyd is not loaded yet") }
        let waiting = closings.filter { $0.tab == tab }.map(\.id)
        let count = tab.flatMap { tabIds.firstIndex(of: $0) }.map { tabs[$0].count + waiting.count } ?? 0
        let evicted = Array(waiting.prefix(max(count - maxPanesPerTab + 1, 0)))
        let first = evicted.map(closeCall)
        for c in closings where evicted.contains(c.id) { c.work.cancel() }
        closings.removeAll { evicted.contains($0.id) }
        closed.formUnion(evicted)
        let create = Call.paneCreate(workspaceId: ws, tabId: tab, cli: cli, cwd: cwd, worktree: worktree.map { WorktreeOption(name: $0) }, prompt: prompt)
        let control = control
        background({
            for c in first { _ = try control.request(c) }
            // plyd answers a close once it has signalled the process, which keeps its place until it ends, 2 s at most.
            let end = Date().addingTimeInterval(first.isEmpty ? 0 : 4)
            while true {
                do {
                    return try control.request(create, as: Pane.self)
                } catch let e as ControlError where e.code == .tabFull && Date() < end {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }) { [weak self] r in
            switch r {
            case .success(let p):
                self?.pendingFocus = p.id
                self?.reload()
            case .failure(let e):
                Log.warn("pane.create failed: \(e)")
                self?.closed.subtract(evicted)
                failed("\(e)")
                if !evicted.isEmpty { self?.reload() }
            }
        }
    }
}

/// The new-pane form, drawn where the pane will be.
struct NewPaneView: View {
    static let widest: CGFloat = 720
    @ObservedObject var model: AppModel
    @ObservedObject var f: NewPaneForm
    let width: CGFloat

    var body: some View {
        let accent = Color(hex: model.accentHex)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("New pane \(model.address(of: f)?.text ?? "")")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(hex: Chrome.text))
                    .fixedSize()
                    .padding(.trailing, 8)
                ForEach([Cli.claude, .codex, .shell], id: \.self) { cli in
                    let on = f.cli == cli
                    PlainButton(action: { f.cli = cli }) {
                        Text(cliName(cli))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(hex: on ? Chrome.term : Chrome.text2))
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .frame(height: 26)
                            .background(on ? Color(hex: Chrome.text) : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Spacer(minLength: 0)
                if width > 520 { hint("⇥ switches") }
            }
            if f.other { search } else { folders }
            VStack(alignment: .leading, spacing: 6) {
                hint("First prompt")
                PromptField(text: $f.prompt, placeholder: f.cli == .shell ? "A shell takes no prompt" : "What should it work on?", editable: f.cli != .shell,
                            keyboard: !f.other, onReturn: model.startForm, onTab: f.nextAgent, onEscape: model.cancelForm)
                    .frame(minHeight: 40, maxHeight: 190)
                    .background(Color(hex: Chrome.term), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            if let e = f.error {
                Text(e).font(.system(size: 12)).foregroundStyle(Color(hex: Chrome.red)).lineLimit(3)
            }
            HStack(spacing: 8) {
                if f.cli == .claude {
                    button("Own worktree", ink: f.worktree ? Chrome.text : Chrome.text2, fill: f.worktree ? Color(hex: model.accentHex, 0.24) : .white.opacity(0.07)) { f.worktree.toggle() }
                    if f.worktree {
                        TextField("", text: $f.name, prompt: Text(AppModel.worktree(for: f.prompt)))
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 9)
                            .frame(maxWidth: 220, minHeight: 30, maxHeight: 30)
                            .background(Color(hex: Chrome.term), in: RoundedRectangle(cornerRadius: 6))
                            .onSubmit(model.startForm)
                            .onExitCommand(perform: model.cancelForm)
                            .help("claude --worktree")
                    }
                }
                Spacer(minLength: 0)
                button("Cancel esc", ink: Chrome.text, fill: .white.opacity(0.08), model.cancelForm)
                button(f.pending ? "Starting…" : "Start ⏎", ink: Chrome.term, fill: accent, bold: true, model.startForm)
                    .disabled(f.pending)
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20)
        .frame(maxWidth: Self.widest)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: Chrome.headerFocus))
        .overlay { PaneEdge(color: accent, width: Chrome.paneBorder, outside: Color(hex: Chrome.bar)).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New pane")
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(Color(hex: Chrome.text2)).fixedSize()
    }

    private func button(_ title: String, ink: UInt32, fill: Color, bold: Bool = false, _ action: @escaping () -> Void) -> some View {
        PlainButton(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: bold ? .semibold : .regular))
                .foregroundStyle(Color(hex: ink))
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(fill, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var folders: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: width < 600 ? 2 : 4), spacing: 6) {
            ForEach(f.places.indices, id: \.self) { i in
                let on = f.places[i].path == f.path
                tile("⌘\(i + 1)", f.places[i].name, on: on) { f.pick(i) }.help(Directories.tilde(f.places[i].path))
            }
            tile(nil, f.places.contains { $0.path == f.path } ? "Other folder…" : f.dir, on: !f.places.contains { $0.path == f.path }) {
                f.other = true
                f.listOpen = true
                f.highlight = 0
                f.dir = ""
            }
        }
    }

    private func tile(_ key: String?, _ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        PlainButton(action: action) {
            HStack(spacing: 7) {
                if let key { Text(key).font(.system(size: 10.5)).opacity(0.85).fixedSize() }
                Text(name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(hex: on ? Chrome.text : 0xB4B9C7))
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background(on ? Color(hex: model.accentHex, 0.24) : .white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    // MARK: any other folder

    private var suggestions: [Directories.Suggestion] {
        f.listOpen ? Array(Directories.suggest(f.dir, start: f.start, recents: model.recents, repos: model.repos ?? []).prefix(6)) : []
    }

    private var search: some View {
        let rows = suggestions
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                KeyField(text: $f.dir, placeholder: "Search folders, or type a path",
                         onChange: { _ in
                             f.listOpen = true
                             f.highlight = 0
                         },
                         onUp: { move(-1) }, onDown: { move(1) },
                         onReturn: {
                             if !take(f.highlight), !f.dir.isEmpty { f.other = false }
                             return true
                         },
                         onEscape: {
                             back()
                             return true
                         })
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Color(hex: Chrome.term), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                button("Browse…", ink: Chrome.text, fill: .white.opacity(0.1), browse)
                button("Back", ink: Chrome.text, fill: .white.opacity(0.1), back)
            }
            if !rows.isEmpty { list(rows) }
        }
    }

    private func back() {
        f.other = false
        if !f.path.hasPrefix("/") { f.dir = Directories.tilde(f.start) }
    }

    private func list(_ rows: [Directories.Suggestion]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, s in
                let (parent, leaf) = s.split()
                HStack(spacing: 0) {
                    Text(parent).foregroundStyle(.secondary)
                    Text(leaf).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    switch s.kind {
                    case .recent: Text("recent").font(.caption).foregroundStyle(.tertiary)
                    case .repo: Text("repo").font(.caption).foregroundStyle(.tertiary)
                    case .completion: EmptyView()
                    }
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(i == f.highlight ? Color(hex: model.accentHex, 0.22) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onTapGesture { _ = take(i) }
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    private func move(_ by: Int) -> Bool {
        let n = suggestions.count
        if n > 0 { f.highlight = ((f.highlight + by) % n + n) % n }
        return true
    }

    private func take(_ i: Int) -> Bool {
        guard let s = suggestions[safe: i] else { return false }
        f.dir = s.path
        f.other = false
        return true
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: f.path.hasPrefix("/") ? f.path : f.start)
        if panel.runModal() == .OK, let url = panel.url {
            f.dir = Directories.tilde(url.path)
            f.other = false
        }
    }
}

/// A button that shows its label only and never takes the keyboard.
struct PlainButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .focusable(false)
    }
}

/// The first prompt: ⏎ starts, ⇧⏎ and ⌥⏎ begin a line, ⇥ and esc go to the form.
private struct PromptField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let editable: Bool
    /// The field has the keyboard, unless the folder search does.
    let keyboard: Bool
    let onReturn: () -> Void
    let onTab: () -> Void
    let onEscape: () -> Void

    final class Prompt: NSTextView {
        var field: PromptField?

        override func keyDown(with e: NSEvent) {
            guard !hasMarkedText(), let field else { return super.keyDown(with: e) }
            switch e.keyCode {
            case 36 where e.modifierFlags.isDisjoint(with: [.shift, .option]), 76 where e.modifierFlags.isDisjoint(with: [.shift, .option]): field.onReturn()
            case 48: field.onTab()
            case 53: field.onEscape()
            default: super.keyDown(with: e)
            }
        }

        override func draw(_ r: NSRect) {
            super.draw(r)
            guard string.isEmpty, let field else { return }
            (field.placeholder as NSString).draw(at: textContainerOrigin.applying(.init(translationX: 5, y: 0)), withAttributes: [
                .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor(hex: Chrome.text3),
            ])
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView(), t = Prompt(usingTextLayoutManager: false)
        t.field = self
        t.delegate = context.coordinator
        t.string = text
        t.font = NSFont(name: Fonts.family, size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        t.textColor = NSColor(hex: Chrome.text)
        t.insertionPointColor = NSColor(hex: Chrome.text)
        t.drawsBackground = false
        t.isRichText = false
        t.allowsUndo = true
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.textContainerInset = NSSize(width: 7, height: 9)
        t.isVerticallyResizable = true
        t.autoresizingMask = [.width]
        s.documentView = t
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        context.coordinator.keyboard = keyboard
        if keyboard { DispatchQueue.main.async { t.window?.makeFirstResponder(t) } }
        return s
    }

    func updateNSView(_ s: NSScrollView, context: Context) {
        guard let t = s.documentView as? Prompt else { return }
        t.field = self
        context.coordinator.text = $text
        if t.string != text { t.string = text }
        if t.isEditable != editable { t.isEditable = editable }
        t.needsDisplay = true
        if context.coordinator.keyboard != keyboard {
            context.coordinator.keyboard = keyboard
            if keyboard { DispatchQueue.main.async { t.window?.makeFirstResponder(t) } }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>?
        var keyboard = false

        func textDidChange(_ n: Notification) {
            if let t = n.object as? NSTextView { text?.wrappedValue = t.string }
        }
    }
}
