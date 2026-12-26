import AppKit
import PlyKit
import SwiftUI

/// The question shown over the panes, of a pane that is not on screen.
struct Card: Equatable {
    let id: PaneID
    /// nil until its dialog was read, and for one ply does not know.
    var question: Question?
    /// Since when it reads as it does.
    var changed: Date
}

extension AppModel {
    /// The form or the overview has the keyboard.
    var covered: Bool { form != nil || overview }
    var here: PaneID? { focusedController?.paneId }
    var waiting: [PaneID] { waitingOrder(allPanes, unread: unread, since: since) }

    // MARK: ⌘J

    /// The next pane that needs the user, then the next that finished unseen, then back to where the round began.
    func nextWaiting() {
        if let id = round.next(waiting, here: here, asked: asked) { focusPane(id, byHand: false) } else { hideOverview() }
    }

    // MARK: the answer card

    /// The panes whose question is not in view, the longest wait first.
    var unseen: [PaneID] {
        waiting.filter { id in
            infos[id]?.needsYou == true && settled[id] != asked[id, default: 0]
                && !(zoomed ? id == here : controllers.contains { $0.paneId == id })
        }
    }

    /// Keeps the shown question until it is settled, so that no other takes its place under a key press, then shows the one that has waited longest.
    func settleCard() {
        let open = askable
        if let card, open.contains(card.id) { return readCard(connection(of: card.id)) }
        if card != nil {
            card = nil
            dropPeeks()
        }
        if !open.isEmpty { raiseCard() }
    }

    private var askable: [PaneID] { covered || here.flatMap { infos[$0]?.needsYou } == true ? [] : unseen }

    /// Shows a card once the user has stayed on one screen for a moment, so that none flickers past or slows the way there.
    private func raiseCard() {
        guard !raising else { return }
        raising = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.raising = false
                guard self.card == nil, let id = self.askable.first else { return }
                guard Date().timeIntervalSince(self.moved) > 0.2 else { return self.raiseCard() }
                self.card = Card(id: id, question: nil, changed: Date())
                self.readCard(self.connection(of: id))
            }
        }
    }

    private func readCard(_ conn: DataConnection?) {
        let q = conn.flatMap { question(on: $0.withReplica { $0.screenText() }) }
        guard card?.question != q else { return }
        card?.question = q
        card?.changed = Date()
    }

    /// Folds the card into the bar; ⌘J still finds the pane, and a new question shows again.
    func foldCard() {
        guard let id = card?.id else { return }
        settled[id] = asked[id, default: 0]
        settleCard()
    }

    func openCard() {
        if let id = card?.id {
            round.visit(id, here: here, asked: asked)
            focusPane(id, byHand: false)
        }
    }

    /// Yes or no to the focused pane when it asks, else to the card: only to a permission dialog that is still the one shown, and yes only when it allows this once and nothing more.
    func answer(_ yes: Bool) {
        guard !covered else { return }
        let id: PaneID, q: Question?
        if let here, infos[here]?.needsYou == true {
            guard Date().timeIntervalSince(askedAt[here] ?? .distantPast) > Self.settling else { return }
            id = here
            q = connection(of: here).flatMap { question(on: $0.withReplica { $0.screenText() }) }
        } else if let shown = card {
            guard Date().timeIntervalSince(shown.changed) > Self.settling else { return }
            readCard(connection(of: shown.id))
            guard card == shown else { return }
            id = shown.id
            q = shown.question
        } else {
            return
        }
        let place = bar.address(of: id)?.text ?? ""
        guard infos[id]?.status == .waitingPermission, let q, !yes || q.plainYes else {
            return show(notice: id == here ? "Pick an answer in the pane" : "\(place) asks for more than yes or no. ⌘J opens it")
        }
        let count = asked[id, default: 0]
        settled[id] = count
        settleCard()
        call(.paneAnswer(paneId: id, answer: yes ? .yes : .no)) { [weak self] r in
            guard let self, case .failure(let e) = r else { return }
            Log.warn("pane.answer failed for pane \(id): \(e)")
            if self.settled[id] == count { self.settled[id] = nil }
            self.settleCard()
            self.show(notice: "\(place) did not take the answer: \(e)")
        }
    }

    /// How long a question has to stand before a key answers it, since a key pressed sooner was meant for what stood there before.
    static let settling = 0.4

    // MARK: panes read off screen

    /// The pane's connection: its controller's when it is on the current screen, else one sized as the pane is on its own screen, so that nothing in it redraws.
    func connection(of id: PaneID) -> DataConnection? {
        if let c = controllers.first(where: { $0.paneId == id }) {
            if !c.conn.sized, let g = geometry(of: id) { c.conn.ensureGrid(g) }
            return c.conn
        }
        if let c = peeks[id] { return c }
        guard let g = geometry(of: id) else { return nil }
        let c = DataConnection(paneId: id)
        c.onWake = { [weak self, weak c] in
            MainActor.assumeIsolated {
                c?.consumeWake()
                self?.woke(id)
            }
        }
        peeks[id] = c
        c.ensureGrid(g)
        return c
    }

    private func geometry(of id: PaneID) -> Geometry? {
        guard gridSize.width > 0, let t = tabs.firstIndex(where: { $0.contains(id) }), let i = tabs[t].firstIndex(of: id) else { return nil }
        let grown = tabZoomed.indices.contains(t) && tabZoomed[t] && tabFocus[t] == i
        let r = (grown ? grownRects(count: tabs[t].count, grown: i, in: gridSize, gutter: Chrome.gutter, sliver: Chrome.sliver)
            : paneRects(count: tabs[t].count, in: gridSize, gutter: Chrome.gutter))[i]
        return TerminalView.geometry(in: CGSize(width: r.width, height: r.height - Chrome.headerHeight), metrics)
    }

    /// New rows came for a pane, on screen or not.
    func woke(_ id: PaneID) {
        if let v = previews[id] {
            v.needsDisplay = true
            if let t = connection(of: id)?.title, titles[id] != t { titles[id] = t }
        }
        if card?.id == id { readCard(connection(of: id)) }
    }

    /// Ends the connections neither the overview nor the card reads.
    func dropPeeks() {
        for (id, c) in peeks where !overview && id != card?.id {
            c.close()
            peeks[id] = nil
        }
    }

    // MARK: the overview

    func toggleOverview() {
        if overview { return hideOverview() }
        guard !allPanes.isEmpty else { return }
        leaveForm()
        setPending(nil)
        overview = true
        settleCard()
        focusedController?.term.window?.makeFirstResponder(nil)
    }

    func hideOverview() {
        guard overview else { return }
        overview = false
        previews = [:]
        setPending(nil)
        settleCard()
        dropPeeks()
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.focusedController?.takeKeyboard() } }
    }

    // MARK: what a pane is at, in words

    /// "Needs you, 4 min", "Running, 4/7", "Finished, 6 min", "zsh".
    func state(of p: Pane) -> String {
        let label = p.chip(unread: unread.contains(p.id), accent: accentHex).label
        if p.status == .running, p.cli != .shell, let pr = p.progress, pr.total > 0 { return "\(label), \(pr.done)/\(pr.total)" }
        guard p.needsYou || (p.status == .idle && p.cli != .shell) else { return label }
        let at = since[p.id] ?? p.lastActivityAt ?? p.createdAt
        return "\(label), \(age(seconds: max(Int(Date().timeIntervalSince1970) - Int(at), 0)))"
    }

    /// The step of a running plan, what a waiting pane wants, else the session's title.
    func matter(of p: Pane) -> String {
        if p.status == .running, let step = p.progress?.current { return step }
        if p.needsYou {
            let q = controllers.contains { $0.paneId == p.id } || peeks[p.id] != nil ? connection(of: p.id).flatMap { question(on: $0.withReplica { $0.screenText() }) } : nil
            if let q { return [q.head, q.body.first ?? q.ask].filter { !$0.isEmpty }.joined(separator: ": ") }
            if let d = p.detail, !d.isEmpty { return p.cli == .claude && p.status == .waitingPermission ? "Wants to use \(d)" : d }
        }
        let title = titles[p.id].flatMap { $0.isEmpty ? nil : $0 } ?? p.title
        return title == state(of: p) ? "" : String(title.drop { !$0.isLetter && !$0.isNumber && $0 != "~" && $0 != "/" })
    }

    /// The project, or the branch where the folder already says the project.
    func name(of p: Pane, in folder: String) -> String {
        p.project == folder ? p.branch ?? folder : p.project ?? cliName(p.cli)
    }

    // MARK: ⌘L

    /// Between where the user stopped reading this pane and the live screen.
    func toggleMark() { focusedController?.term.toggleMark() }
}
