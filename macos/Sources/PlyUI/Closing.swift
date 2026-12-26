import AppKit
import PlyKit
import SwiftUI

/// A pane closed on screen; its process runs until the time to bring it back is over.
struct Closing: Identifiable {
    let id: PaneID
    let tab: UInt64
    /// Its place among its tab's panes.
    let index: Int
    /// "1.3 payments-api"
    let name: String
    let work: DispatchWorkItem

    static let seconds = 8.0
}

extension AppModel {
    /// Closes the focused pane without a question; plyd hears of it only when the time to undo is over.
    func closeFocused() {
        guard !covered, let c = focusedController, tabIds.indices.contains(active) else { return }
        let id = c.paneId, i = focused, bar = self.bar
        let name = [bar.address(of: id)?.text, infos[id].map { $0.project ?? cliName($0.cli) }].compactMap { $0 }.joined(separator: " ")
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self, self.closings.contains(where: { $0.id == id }) { self.close([id]) } } }
        closings.append(Closing(id: id, tab: tabIds[active], index: i, name: name, work: work))
        DispatchQueue.main.asyncAfter(deadline: .now() + Closing.seconds, execute: work)
        tabs[active].remove(at: i)
        if tabs[active].count < 2 { tabZoomed[active] = false }
        round.forget(id)
        if tabs[active].isEmpty, let f = bar.index(ofTab: active) {
            let screens = bar[f].screens.filter { $0 != active }
            showTab(screens.first { $0 > active } ?? screens.last ?? self.bar[safe: min(f, self.bar.count - 1)]?.screens.first ?? active)
        } else {
            tabFocus[active] = min(i, tabs[active].count - 1)
            showTab(active)
        }
    }

    /// Brings the pane closed last back to its place.
    func undoClose() {
        guard let c = closings.popLast() else { return }
        c.work.cancel()
        guard let t = tabIds.firstIndex(of: c.tab) else { return reload() }
        leaveForm()
        tabs[t] = reopened(tabs[t], pane: c.id, at: c.index)
        tabFocus[t] = tabs[t].firstIndex(of: c.id) ?? 0
        showTab(t)
    }

    /// Closes panes for good, stopping what still runs in them.
    func close(_ ids: [PaneID]) {
        for c in closings where ids.contains(c.id) { c.work.cancel() }
        closings.removeAll { ids.contains($0.id) }
        closed.formUnion(ids)
        for id in ids {
            call(closeCall(id)) { [weak self] r in
                guard case .failure(let e) = r else { return }
                Log.warn("pane.close failed for pane \(id): \(e)")
                self?.closed.remove(id)
                self?.show(notice: "Closing the pane failed: \(e)")
                self?.reload()
            }
        }
    }

    /// Before the app quits, which nobody can undo; blocks until plyd has taken each close.
    func closeNow() {
        for c in closings {
            c.work.cancel()
            do {
                _ = try control.request(closeCall(c.id))
            } catch {
                Log.warn("pane.close failed for pane \(c.id): \(error)")
            }
        }
        closings = []
    }

    func closeCall(_ id: PaneID) -> Call {
        let s = infos[id]?.status
        return .paneClose(paneId: id, kill: s != .exited && s != .lost)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// "Closed 1.3 payments-api", with the way back and a line that runs out with the time for it.
struct ClosedToast: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let last = model.closings.last {
            HStack(spacing: 12) {
                Text("Closed \(last.name)\(model.closings.count > 1 ? " and \(model.closings.count - 1) more" : "")")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: Chrome.text))
                    .lineLimit(1)
                Button { model.undoClose() } label: {
                    Text("Undo ⌘Z")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: Chrome.text))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: 40)
            .background(Color(hex: 0x262A36))
            .overlay(alignment: .bottomLeading) { Drain(color: NSColor(hex: model.accentHex)).frame(height: 2).id(last.id) }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 13, y: 10)
            .fixedSize()
        }
    }
}

/// A line that shrinks to nothing, by Core Animation, so that it costs the main thread no frame.
private struct Drain: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let line = CALayer()
        v.wantsLayer = true
        line.backgroundColor = color.cgColor
        line.anchorPoint = .zero
        line.bounds = CGRect(x: 0, y: 0, width: 4000, height: 2)
        v.layer?.addSublayer(line)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let line = v.layer?.sublayers?.first, line.animation(forKey: "drain") == nil, v.bounds.width > 0 else { return }
            line.bounds.size.width = 0
            let a = CABasicAnimation(keyPath: "bounds.size.width")
            (a.fromValue, a.toValue, a.duration) = (v.bounds.width, 0, Closing.seconds)
            line.add(a, forKey: "drain")
        }
    }
}
