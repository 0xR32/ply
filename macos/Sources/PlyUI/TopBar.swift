import AppKit
import PlyKit
import SwiftUI

/// The bar: one item per folder with a cell for each of its panes, the "need you" pill, the accounts and plyd's restart.
struct TopBar: View {
    @ObservedObject var model: AppModel
    var trafficLights: Bool

    var body: some View {
        let bar = model.bar
        HStack(spacing: 4) {
            GeometryReader { g in
                let named = width(bar, names: true) <= g.size.width
                Group {
                    if named || width(bar, names: false) <= g.size.width {
                        strip(bar, names: named)
                    } else {
                        let here = bar.index(ofTab: model.active) ?? 0
                        ScrollViewReader { s in
                            ScrollView(.horizontal, showsIndicators: false) { strip(bar, names: false) }
                                .onAppear { s.scrollTo(here, anchor: .center) }
                                .onChange(of: here) { s.scrollTo(here, anchor: .center) }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            WaitingPill(model: model)
            AccountButton(model: model)
            RestartButton(model: model)
        }
        .padding(.leading, trafficLights ? Chrome.barLeading : 10)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(WindowDragArea())
        .background(Color(hex: Chrome.bar))
    }

    /// The strip's width, added up here because measuring its variants with ViewThatFits took longer than drawing the panes.
    private func width(_ bar: [Folder], names: Bool) -> CGFloat {
        bar.reduce(30) { sum, f in
            let named = names || f.screens.contains(model.active)
            let cells = CGFloat(min(f.ids.count, Chrome.barCells)) * 20 + CGFloat(f.screens.count) * 7 + (f.ids.count > Chrome.barCells ? 32 : 0)
            return sum + 40 + cells + (named ? 6 + FolderTab.width(of: f.name) : 0)
        }
    }

    private func strip(_ bar: [Folder], names: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(bar.indices, id: \.self) { i in
                FolderTab(model: model, folder: bar[i], index: i, named: names || bar[i].screens.contains(model.active))
            }
            Button { model.openForm(.screen) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(hex: Chrome.text2))
            .help("New pane on its own screen (⌘T)")
        }
        .fixedSize()
    }
}

struct FolderTab: View {
    @ObservedObject var model: AppModel
    let folder: Folder
    let index: Int
    let named: Bool
    @State private var hover = false
    private static var widths: [String: CGFloat] = [:]

    /// The room a name gets: its own width in the bold face, at most 180, so that going there moves nothing in the bar.
    static func width(of name: String) -> CGFloat {
        if let w = widths[name] { return w }
        let w = min((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width.rounded(.up) + 1, 180)
        widths[name] = w
        return w
    }

    var body: some View {
        let active = folder.screens.contains(model.active)
        let folded = folder.folded(limit: Chrome.barCells, focused: model.focusedController?.paneId, state: model.cell)
        let digits = model.hints || model.overview || model.pending == index
        let shown = digits ? folder.ids : folder.ids.filter { !folded.contains($0) }
        HStack(spacing: 2) {
            Button { model.goFolder(index) } label: {
                HStack(spacing: 6) {
                    KeyCap(text: "\(index + 1)", lit: model.hints || model.overview ? .hint : .off)
                    if named {
                        Text(folder.name)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(Color(hex: active ? Chrome.text : Chrome.text2))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: Self.width(of: folder.name), alignment: .leading)
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(index < 9 ? "\(folder.name) (⌘\(index + 1))" : folder.name)
            HStack(spacing: 5) {
                ForEach(folder.screens.indices, id: \.self) { s in
                    let ids = folder.panes[s].filter(shown.contains)
                    if !ids.isEmpty {
                        HStack(spacing: 0) {
                            ForEach(ids, id: \.self) { id in
                                PaneCell(model: model, id: id, address: Address(folder: index + 1, pane: (folder.ids.firstIndex(of: id) ?? 0) + 1),
                                         digit: digits && (folder.ids.firstIndex(of: id) ?? 9) < 9, pending: model.pending == index)
                            }
                        }
                        .padding(.horizontal, 1)
                        .frame(height: 24)
                        .background(Color.white.opacity(folder.screens.count < 2 ? 0 : folder.screens[s] == model.active ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            if !digits, !folded.isEmpty { more(folded) }
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 28)
        .background(Color.white.opacity(active ? 0.1 : hover ? 0.06 : 0.03), in: RoundedRectangle(cornerRadius: 7))
        .onHover { hover = $0 }
    }

    private func more(_ ids: [PaneID]) -> some View {
        PlainButton(action: model.toggleOverview) {
            Text("+\(ids.count)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color(hex: Chrome.text2))
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        }
        .fixedSize()
        .help("\(ids.count) more you have read (⌘E)")
        .accessibilityLabel("\(ids.count) more you have read")
    }
}

/// A small square that names a key: grey at rest, accent for the focused pane, white while ⌘ is held.
struct KeyCap: View {
    enum Light: Equatable { case off, hint, accent(UInt32) }
    let text: String
    let lit: Light

    var body: some View {
        let (fill, ink): (Color, UInt32) = switch lit {
        case .off: (.white.opacity(0.08), Chrome.text2)
        case .hint: (Color(hex: Chrome.text), Chrome.term)
        case .accent(let c): (Color(hex: c), Chrome.term)
        }
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color(hex: ink))
            .fixedSize()
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16, maxHeight: 16)
            .background(fill, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// One pane in the bar: its state by shape and brightness, or its digit while ⌘ is held.
struct PaneCell: View {
    @ObservedObject var model: AppModel
    let id: PaneID
    let address: Address
    let digit: Bool
    let pending: Bool

    var body: some View {
        let state = model.cell(id)
        let focused = model.focusedController?.paneId == id
        Button { model.focusPane(id) } label: {
            ZStack {
                if digit {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(pending ? Color(hex: model.accentHex) : state == .needsYou ? Color(hex: Chrome.amber) : .white.opacity(0.17))
                    Text("\(address.pane)")
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: pending || state == .needsYou ? Chrome.bar : Chrome.text))
                } else {
                    CellGlyph(state: state, accent: Color(hex: model.accentHex))
                }
                RoundedRectangle(cornerRadius: 6.5)
                    .inset(by: -1.5)
                    .strokeBorder(Color(hex: model.accentHex), lineWidth: 1.5)
                    .opacity(focused ? 1 : 0)
            }
            .frame(width: 18, height: 18)
            .keyframeAnimator(initialValue: 1.0, trigger: Motion.reduced ? 0 : model.asked[id] ?? 0) { v, s in
                v.scaleEffect(s)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(1.35, duration: 0.15)
                    CubicKeyframe(1, duration: 0.15)
                    CubicKeyframe(1.35, duration: 0.15)
                    CubicKeyframe(1, duration: 0.15)
                }
            }
            .frame(width: 20, height: 24)
            .contentShape(Rectangle())
            .background {
                if state == .needsYou {
                    GeometryReader { g in
                        let _ = model.cellAt[id] = g.frame(in: .global).midX
                        Color.clear
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .help(model.describe(id))
        .accessibilityLabel(model.describe(id))
    }
}

/// A cell's picture, drawn in an 18-point square.
struct CellGlyph: View {
    let state: CellState
    let accent: Color

    var body: some View {
        let faint = Color.white.opacity(0.05)
        switch state {
        case .needsYou:
            glyph(Color(hex: Chrome.amber), Color(hex: Chrome.bar), 2.3) { $0.line([(9, 4.6), (9, 9.6)]); $0.line([(9, 12.9), (9, 13)]) }
        case .running(let done):
            ZStack(alignment: .bottom) {
                accent.opacity(0.17)
                accent.opacity(0.4).frame(height: 18 * done)
                Path { $0.line([(7, 5.6), (7, 12.4), (12.2, 9)]); $0.closeSubpath() }.fill(accent)
                Path { $0.line([(7, 5.6), (7, 12.4), (12.2, 9)]); $0.closeSubpath() }.fill(.white.opacity(0.5))
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
        case .finished(planDone: true):
            glyph(Color(hex: Chrome.text), Color(hex: Chrome.bar), 2.2) { $0.line(Self.check) }
        case .finished(planDone: false):
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.13))
                Circle().fill(.white).frame(width: 8.4, height: 8.4)
            }
        case .yourTurn(planDone: true):
            glyph(faint, Color(hex: Chrome.text2), 1.6) { $0.line(Self.check) }
        case .yourTurn(planDone: false):
            glyph(faint, Color(hex: Chrome.text3), 1.5) { $0.addEllipse(in: CGRect(x: 5.6, y: 5.6, width: 6.8, height: 6.8)) }
        case .shell:
            glyph(faint, Color(hex: Chrome.text2), 1.5) { $0.line([(5.6, 6.2), (8.6, 9), (5.6, 11.8)]); $0.line([(10, 12.2), (13.2, 12.2)]) }
        case .failed:
            glyph(Color(hex: Chrome.red, 0.2), Color(hex: Chrome.red), 1.9) { $0.line([(6, 6), (12, 12)]); $0.line([(12, 6), (6, 12)]) }
        case .ended:
            glyph(faint, Color(hex: Chrome.text3), 1.6) { $0.line([(6, 9), (12, 9)]) }
        }
    }

    private static let check: [(CGFloat, CGFloat)] = [(5.2, 9.4), (7.8, 12), (12.8, 6.4)]

    private func glyph(_ fill: Color, _ ink: Color, _ width: CGFloat, _ draw: @escaping (inout Path) -> Void) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(fill)
            Path(draw).stroke(ink, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }
}

private extension Path {
    mutating func line(_ points: [(CGFloat, CGFloat)]) {
        addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
    }
}

/// How many panes need you and how many finished while you were elsewhere, then the way back to where the round began; a click goes on, as ⌘J does.
struct WaitingPill: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let open = model.allPanes
        let waiting = open.filter(\.needsYou).count
        let finished = open.filter { model.unread.contains($0.id) }.count
        let home = model.round.left(model.waiting, here: model.here, asked: model.asked).isEmpty ? model.round.home.flatMap { $0 == model.here ? nil : model.bar.address(of: $0)?.text } : nil
        if waiting + finished > 0 || home != nil {
            Button { model.nextWaiting() } label: {
                HStack(spacing: 7) {
                    if waiting > 0 {
                        Text(waiting == 1 ? "1 needs you" : "\(waiting) need you")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(hex: Chrome.amber))
                    }
                    if finished > 0 {
                        Text("\(finished) finished")
                            .font(.system(size: 11.5, weight: waiting > 0 ? .medium : .semibold))
                            .foregroundStyle(Color(hex: Chrome.text))
                    }
                    if let home {
                        Text("Back to \(home)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(hex: model.accentHex))
                    }
                    Text("⌘J")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(hex: home != nil ? model.accentHex : waiting > 0 ? Chrome.amber : Chrome.text2).opacity(0.8))
                }
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(home != nil ? Color(hex: model.accentHex, 0.18) : waiting > 0 ? Color(hex: Chrome.amber, 0.16) : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to the next pane that needs you, then to the finished ones, then back")
        }
    }
}

struct AccountButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.accounts != nil || model.codex != nil {
            Button { AccountMenu.show(model) } label: {
                HStack(spacing: 10) {
                    if let a = model.accounts {
                        who(dot: a.signingIn != nil ? Chrome.amber : a.current.map { ["team", "enterprise"].contains($0.plan ?? "") ? model.accentHex : Chrome.mint } ?? Chrome.idle,
                            text: a.signingIn != nil ? "Signing in to Claude…" : a.current == nil ? "Claude signed out" : "Claude")
                    }
                    if let c = model.codex {
                        who(dot: c.signingIn != nil ? Chrome.amber : c.current == nil ? Chrome.idle : Chrome.mint,
                            text: c.signingIn != nil ? "Signing in to Codex…" : c.current == nil ? "Codex signed out" : "Codex")
                    }
                }
                .pill()
            }
            .buttonStyle(.plain)
            .help(([model.accounts?.current.map { "Claude: \(claudeWho($0))" }, model.codex?.current.map { "Codex: \(codexWho($0))" }].compactMap { $0 } + ["Accounts (⌘⇧A)"]).joined(separator: "\n"))
        }
    }

    private func who(dot: UInt32, text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Color(hex: dot)).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11)).foregroundStyle(Color(hex: Chrome.text2)).fixedSize()
        }
    }
}

struct RestartButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { model.restartPlyd() } label: {
            Text(model.restarting ? "Restarting plyd…" : "Restart plyd")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: Chrome.text2))
                .fixedSize()
                .pill()
        }
        .buttonStyle(.plain)
        .disabled(model.restarting)
        .help("Starts plyd again, on this version of ply. Claude and Codex go on with their conversations.")
    }
}

private extension View {
    /// A quiet button's shape at the bar's right end.
    func pill() -> some View {
        padding(.horizontal, 9)
            .frame(height: 24)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }
}

/// The bar's empty space: drags the window, and a double click does what the title bar's would.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with e: NSEvent) {
            guard let w = window else { return }
            if e.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": w.performMiniaturize(nil)
                case "None": break
                default: w.performZoom(nil)
                }
                return
            }
            w.performDrag(with: e)
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}
}
