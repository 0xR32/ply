import AppKit
import PlyKit
import SwiftUI

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                TopBar(model: model, trafficLights: g.safeAreaInsets.top > 0)
                    .frame(height: g.safeAreaInsets.top > 0 ? g.safeAreaInsets.top : Chrome.barHeight)
                PaneGrid(model: model)
                    .padding([.horizontal, .bottom], Chrome.gutter)
            }
            .overlay(alignment: .topTrailing) {
                if let card = model.card {
                    let left = g.size.width - Chrome.cardEdge - 440
                    Arrive(way: .point(CGSize(width: (model.cellAt[card.id] ?? g.size.width) - left, height: -32)), seconds: Motion.card, content: CardView(model: model, card: card))
                        .shadow(color: .black.opacity(0.5), radius: 17, y: 14)
                        .padding(.top, (g.safeAreaInsets.top > 0 ? g.safeAreaInsets.top : Chrome.barHeight) + 7)
                        .padding(.trailing, Chrome.cardEdge)
                        .id(card.id)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .animation(.easeOut(duration: Motion.leave), value: model.card?.id)
            .ignoresSafeArea()
        }
        .background(Color(hex: Chrome.bar))
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                notice
                ClosedToast(model: model)
            }
            .padding(.bottom, 22)
        }
        .animation(.easeOut(duration: 0.15), value: model.notice)
        .animation(.easeOut(duration: Motion.leave), value: model.closings.isEmpty)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var notice: some View {
        if let n = model.notice {
            Text(n)
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: Chrome.text))
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(hex: 0x1C1F28), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
                .padding(.horizontal, 40)
                .transition(.opacity)
        }
    }
}

/// A one-pixel line at the screen's scale.
struct Hairline: View {
    @Environment(\.displayScale) private var scale

    var body: some View {
        Rectangle()
            .fill(Chrome.hairline)
            .frame(height: 1 / scale)
    }
}

// MARK: panes

/// The current tab's panes, and the tab just left while it slides away.
struct PaneGrid: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let bar = model.bar
        GeometryReader { g in
            let _ = model.gridSize = g.size
            ZStack(alignment: .topLeading) {
                if model.controllers.isEmpty, model.form == nil {
                    VStack(spacing: 10) {
                        Text("No panes")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: Chrome.text2))
                        Button("New Pane") { model.openForm(.screen) }
                            .controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(model.stages) { s in
                    Slide(stage: s, content: panes(s, bar, in: g.size))
                        .frame(width: g.size.width, height: g.size.height)
                        .zIndex(s.exit == nil ? 1 : 0)
                }
                if let f = model.form {
                    let r = place(of: f, in: g.size)
                    Arrive(way: .back, seconds: Motion.card, content: NewPaneView(model: model, f: f, width: min(r.width, NewPaneView.widest)))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .zIndex(2)
                }
                if model.overview {
                    Arrive(way: .back, seconds: Motion.overview, content: OverviewPanel(model: model, size: g.size))
                        .frame(width: g.size.width, height: g.size.height)
                        .zIndex(3)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .animation(.easeOut(duration: Motion.leave), value: model.overview)
        }
    }

    /// The new pane's own frame, larger where the form would not fit, toward the middle of the screen.
    private func place(of f: NewPaneForm, in size: CGSize) -> CGRect {
        guard f.target == .here, let r = paneRects(count: model.controllers.count + 1, in: size, gutter: Chrome.gutter).last else { return CGRect(origin: .zero, size: size) }
        let w = min(max(r.width, 460), size.width), h = min(max(r.height, 380), size.height)
        return CGRect(x: r.maxX - w, y: r.maxY - h, width: w, height: h)
    }

    private func panes(_ s: Stage, _ bar: [Folder], in size: CGSize) -> some View {
        let n = s.controllers.count, forming = s.exit == nil && model.form?.target == .here
        let grown = n > 1 && !forming ? s.zoomed : nil
        let rects = grown.map { grownRects(count: n, grown: $0, in: size, gutter: Chrome.gutter, sliver: Chrome.sliver) }
            ?? paneRects(count: forming ? n + 1 : n, in: size, gutter: Chrome.gutter)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(s.controllers.enumerated()), id: \.element.paneId) { i, c in
                let r = rects[i]
                if grown != nil, grown != i {
                    Sliver(model: model, id: c.paneId, height: r.height)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                } else {
                    PaneView(c: c, model: model, address: bar.address(of: c.paneId)?.text ?? "", unread: model.unread.contains(c.paneId), hints: model.hints,
                             arrow: model.hints && grown == nil && s.exit == nil ? Direction.allCases.first { neighbour(of: model.focused, count: n, $0) == i } : nil,
                             alone: n == 1 || forming, width: r.width)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// Hosts one tab's panes in a view whose layer Core Animation moves, so that work on the main thread costs the slide no frame.
struct Slide<Content: View>: NSViewRepresentable {
    let stage: Stage
    let content: Content

    func makeNSView(context: Context) -> SlideView<Content> {
        SlideView(content, from: stage.entry)
    }

    func updateNSView(_ v: SlideView<Content>, context: Context) {
        v.host.rootView = content
        v.go(to: stage.exit)
    }
}

final class SlideView<Content: View>: NSView {
    let host: NSHostingView<Content>
    private var exit: CGSize?

    init(_ content: Content, from entry: CGSize?) {
        host = NSHostingView(rootView: content)
        super.init(frame: .zero)
        wantsLayer = true
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        if let entry { move(from: (entry, 0), to: (.zero, 1)) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { exit == nil ? super.hitTest(p) : nil }

    /// Slides out toward `to`, or back in with nil, from wherever an unfinished slide has brought the panes.
    func go(to: CGSize?) {
        guard to != exit else { return }
        let now = host.layer?.presentation()
        let from = (now?.value(forKeyPath: "transform.translation") as? CGSize ?? exit ?? .zero, now?.opacity ?? (exit == nil ? 1 : 0))
        exit = to
        host.alphaValue = to == nil ? 1 : 0
        move(from: from, to: (to ?? .zero, to == nil ? 1 : 0))
    }

    private func move(from: (CGSize, Float), to: (CGSize, Float)) {
        let shift = CABasicAnimation(keyPath: "transform.translation"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        (shift.fromValue, shift.toValue) = (from.0, to.0)
        (fade.fromValue, fade.toValue) = (from.1, to.1)
        both.animations = [shift, fade]
        both.duration = Motion.slide
        both.timingFunction = Motion.curve
        host.layer?.add(both, forKey: "slide")
    }
}

/// The pane card's rounded outline, concentric with the window's corners where macOS can say what those are.
struct PaneEdge: View {
    var color: Color
    var width: CGFloat
    /// Paints this over the corners outside the outline, which also covers the AppKit terminal beneath.
    var outside: Color?

    var body: some View {
        if #available(macOS 26, *) {
            let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(Chrome.paneRadius)), isUniform: true)
            ZStack {
                if let outside { Rectangle().subtracting(shape).fill(outside) }
                shape.stroke(color, lineWidth: width).padding(width / 2)
            }
        } else {
            let shape = RoundedRectangle(cornerRadius: Chrome.paneRadius, style: .continuous)
            ZStack {
                if let outside { Rectangle().subtracting(shape).fill(outside) }
                shape.strokeBorder(color, lineWidth: width)
            }
        }
    }
}

struct PaneView: View {
    @ObservedObject var c: PaneController
    let model: AppModel
    let address: String
    let unread: Bool
    let hints: Bool
    let arrow: Direction?
    /// The tab's only pane, which needs no mark for having the keyboard.
    let alone: Bool
    let width: CGFloat

    var body: some View {
        let edge: UInt32? = c.shown?.needsYou == true ? Chrome.amber : c.focused && !alone ? model.accentHex : nil
        VStack(spacing: 0) {
            PaneHeader(c: c, accent: model.accentHex, address: address, unread: unread, hints: hints, arrow: arrow, width: width)
                .onTapGesture(count: 2) {
                    model.focusPane(c.paneId)
                    model.toggleZoom()
                }
                .onTapGesture { c.clicked() }
            if c.findOpen { FindBar(c: c) }
            TerminalHost(c: c)
        }
        .overlay {
            PaneEdge(color: edge.map { Color(hex: $0) } ?? Chrome.hairline, width: edge == nil ? 1 : Chrome.paneBorder, outside: Color(hex: Chrome.bar))
                .allowsHitTesting(false)
        }
    }
}

struct PaneHeader: View {
    @ObservedObject var c: PaneController
    let accent: UInt32
    let address: String
    let unread: Bool
    let hints: Bool
    let arrow: Direction?
    let width: CGFloat

    var body: some View {
        let p = c.shown
        HStack(spacing: 8) {
            KeyCap(text: address, lit: hints ? .hint : c.focused ? .accent(accent) : .off)
            Text(p?.project ?? c.displayTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: c.focused ? Chrome.text : Chrome.text2))
                .lineLimit(1)
                .layoutPriority(1)
            if width > 380, let where_ = location(p) {
                Text(where_)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: Chrome.text3))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let n = c.fresh, width > 420, c.scrolledBy == nil {
                Button { c.term.toggleMark() } label: {
                    Text("+\(n) \(n == 1 ? "line" : "lines") ⌘L")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: accent))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("To where you stopped reading")
            }
            if let n = c.scrolledBy {
                Button { c.term.scrollToLive() } label: {
                    Text("↑ \(n) \(n == 1 ? "line" : "lines")\(c.term.atMark ? " ⌘L" : "")")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: accent))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Back to the live screen")
            }
            if let pr = p?.progress, pr.total > 0, p?.needsYou == false {
                HStack(spacing: 8) {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(Color(hex: accent)).frame(width: 40 * min(CGFloat(pr.done) / CGFloat(pr.total), 1))
                    }
                    .frame(width: 40, height: 3)
                    Text("\(pr.done)/\(pr.total)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: Chrome.text3))
                        .fixedSize()
                }
                .help(pr.current ?? "")
                if width > 440, p?.status == .running, let step = pr.current {
                    Text(step).font(.system(size: 11)).foregroundStyle(Color(hex: Chrome.text2)).lineLimit(1).truncationMode(.tail)
                }
            }
            if width > 640, let p, p.cli != .shell {
                Text(p.modelSeen ?? p.cli.rawValue)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: Chrome.text3))
                    .lineLimit(1)
                    .fixedSize()
            }
            if let p {
                let chip = p.chip(unread: unread, accent: accent)
                Text(chip.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: chip.ink))
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .frame(height: 17)
                    .background(chip.fill, in: RoundedRectangle(cornerRadius: 4))
                    .help(p.detail ?? "")
            }
            if let arrow { KeyCap(text: arrow.arrow, lit: .hint) }
        }
        .padding(.horizontal, 9)
        .frame(height: Chrome.headerHeight)
        .background(Color(hex: c.focused ? Chrome.headerFocus : Chrome.header), ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
    }

    private func location(_ p: Pane?) -> String? {
        guard let p else { return nil }
        let parts = [p.branch, p.worktreeSeen ?? p.gitWorktree].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Hosts the pane's long-lived terminal view in whatever container SwiftUI builds for it.
struct TerminalHost: NSViewRepresentable {
    let c: PaneController

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        attach(to: v)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        if c.term.superview !== v { attach(to: v) }
    }

    private func attach(to v: NSView) {
        c.term.removeFromSuperview()
        c.term.frame = v.bounds
        c.term.autoresizingMask = [.width, .height]
        v.addSubview(c.term)
        if c.focused {
            DispatchQueue.main.async { MainActor.assumeIsolated { c.takeKeyboard() } }
        }
    }
}

struct FindBar: View {
    @ObservedObject var c: PaneController

    var body: some View {
        HStack(spacing: 8) {
            KeyField(
                text: Binding(get: { c.findQuery }, set: { c.setQuery($0) }), placeholder: "Find in scrollback", search: true, focus: c.findFocus,
                onUp: { c.stepMatch(older: true); return true },
                onDown: { c.stepMatch(older: false); return true },
                onReturn: { c.stepMatch(older: true); return true },
                onEscape: { c.closeFind(); return true }
            )
            .frame(width: 240)
            Text(c.findCount)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Color(hex: Chrome.text2))
            Spacer()
            ControlGroup {
                Button { c.stepMatch(older: true) } label: { Image(systemName: "chevron.up") }
                    .help("Older match (↑ or ⏎)")
                Button { c.stepMatch(older: false) } label: { Image(systemName: "chevron.down") }
                    .help("Newer match (↓)")
            }
            .fixedSize()
            Button("Done") { c.closeFind() }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color(hex: Chrome.headerFocus), ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Hairline() }
    }
}
