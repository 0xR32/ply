import AppKit
import PlyKit
import SwiftUI

/// Hosts a view that arrives by Core Animation, so that work on the main thread costs it no frame.
struct Arrive<Content: View>: NSViewRepresentable {
    enum Way {
        /// From slightly too large, as when stepping back.
        case back
        /// Out of a point, given from the view's top left corner.
        case point(CGSize)
    }

    let way: Way
    let seconds: Double
    let content: Content

    func makeNSView(context: Context) -> ArriveView<Content> { ArriveView(self) }
    func updateNSView(_ v: ArriveView<Content>, context: Context) { v.host.rootView = content }

    func sizeThatFits(_ p: ProposedViewSize, nsView v: ArriveView<Content>, context: Context) -> CGSize? {
        if case .point = way { v.host.intrinsicContentSize } else { nil }
    }
}

final class ArriveView<Content: View>: NSView {
    let host: NSHostingView<Content>
    private var arrival: Arrive<Content>?

    init(_ a: Arrive<Content>) {
        host = NSHostingView(rootView: a.content)
        arrival = a
        super.init(frame: .zero)
        wantsLayer = true
        if case .point = a.way { host.sizingOptions = [.intrinsicContentSize] } else { host.sizingOptions = [] }
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard let a = arrival, bounds.width > 0, window != nil, let layer = host.layer else { return }
        arrival = nil
        let fade = CABasicAnimation(keyPath: "opacity"), all = CAAnimationGroup()
        (fade.fromValue, fade.toValue, fade.duration) = (0, 1, a.seconds * 0.7)
        all.animations = [fade]
        if !Motion.reduced {
            let grow = CABasicAnimation(keyPath: "transform")
            let from = switch a.way {
            case .back: CATransform3DConcat(CATransform3DMakeScale(1.05, 1.05, 1), CATransform3DMakeTranslation(-bounds.width * 0.025, -bounds.height * 0.025, 0))
            case .point(let p): CATransform3DConcat(CATransform3DMakeScale(0.04, 0.04, 1), CATransform3DMakeTranslation(p.width, p.height, 0))
            }
            (grow.fromValue, grow.toValue, grow.duration) = (from, CATransform3DIdentity, a.seconds)
            all.animations?.append(grow)
        }
        all.duration = a.seconds
        all.timingFunction = Motion.curve
        layer.add(all, forKey: "arrive")
    }
}

// MARK: the answer card

/// The question of a pane that is not on screen, with its answers.
struct CardView: View {
    @ObservedObject var model: AppModel
    let card: Card
    private static let lines = 12

    var body: some View {
        let p = model.infos[card.id], waiting = model.unseen
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(model.bar.address(of: card.id)?.text ?? "")
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: Chrome.bar))
                    .padding(.horizontal, 6)
                    .frame(height: 17)
                    .background(Color(hex: Chrome.amber), in: RoundedRectangle(cornerRadius: 4))
                Text(p?.project ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: Chrome.text)).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 15)) { _ in Text(waits(p)) }
                Spacer(minLength: 0)
                if waiting.count > 1 { Text("1 of \(waiting.count)") }
                PlainButton(action: model.foldCard) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
                .help("Fold into the bar")
                .accessibilityLabel("Fold into the bar")
            }
            .font(.system(size: 12))
            .foregroundStyle(Color(hex: Chrome.text2))
            matter(p)
            HStack(spacing: 8) {
                if p?.status == .waitingPermission, let q = card.question {
                    if q.plainYes { button("Yes ⌘Y", ink: Chrome.bar, fill: Color(hex: Chrome.amber)) { model.answer(true) } }
                    button("No ⌘.", ink: Chrome.text, fill: .white.opacity(0.1)) { model.answer(false) }
                }
                Spacer(minLength: 0)
                button("Open ⌘J", ink: Chrome.text, fill: .white.opacity(0.1)) { model.openCard() }
            }
        }
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 14, trailing: 14))
        .frame(width: 440)
        .background(Color(hex: 0x1C1F28), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(hex: Chrome.amber, 0.55), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waiting question")
    }

    private func waits(_ p: Pane?) -> String {
        guard let p else { return "" }
        let a = age(seconds: max(Int(Date().timeIntervalSince1970) - Int(model.since[p.id] ?? p.lastActivityAt ?? p.createdAt), 0))
        return a == "now" ? "just now" : "waits \(a)"
    }

    private func matter(_ p: Pane?) -> some View {
        let q = card.question, body = q?.body ?? []
        let head = q?.head.isEmpty == false ? q!.head : p?.detail ?? "Asks a question"
        return VStack(alignment: .leading, spacing: 0) {
            Text(head).foregroundStyle(Color(hex: Chrome.amber)).lineLimit(2)
            if !body.isEmpty { Text(body.prefix(Self.lines).joined(separator: "\n")) }
            if body.count > Self.lines { Text("+\(body.count - Self.lines) more lines").foregroundStyle(Color(hex: Chrome.amber)) }
            if let q { Text(q.ask).foregroundStyle(Color(hex: Chrome.text2)) }
        }
        .font(.custom(Fonts.family, size: 12.5))
        .foregroundStyle(Color(hex: Chrome.text))
        .lineSpacing(1.5)
        .padding(.vertical, 9)
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: Chrome.term), in: RoundedRectangle(cornerRadius: 7))
    }

    private func button(_ title: String, ink: UInt32, fill: Color, _ action: @escaping () -> Void) -> some View {
        PlainButton(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: ink))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(fill, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

// MARK: the overview

/// Every pane in its place under its folder's name; two digits or a click go to one.
struct OverviewPanel: View {
    @ObservedObject var model: AppModel
    let size: CGSize

    var body: some View {
        let bar = model.bar, o = PlyKit.overview(bar, in: size)
        ScrollView(.vertical, showsIndicators: o.size.height > size.height) {
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                ZStack(alignment: .topLeading) {
                    ForEach(bar.indices, id: \.self) { i in
                        let lit = model.pending == i, dim = model.pending != nil && !lit
                        HStack(spacing: 8) {
                            BigCap(text: "\(i + 1)", fill: lit ? model.accentHex : Chrome.text)
                            Text(bar[i].name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color(hex: bar[i].screens.contains(model.active) ? Chrome.text : 0xB4B9C7))
                                .lineLimit(1)
                        }
                        .frame(width: o.titles[i].width, height: 20, alignment: .leading)
                        .offset(x: o.titles[i].minX, y: o.titles[i].minY)
                        .opacity(dim ? 0.4 : 1)
                        ForEach(Array(bar[i].ids.enumerated()), id: \.element) { n, id in
                            if let r = o.panes[id], let p = model.infos[id] {
                                Tile(model: model, pane: p, digit: n + 1, lit: lit, name: model.name(of: p, in: bar[i].name))
                                    .frame(width: r.width, height: r.height)
                                    .offset(x: r.minX, y: r.minY)
                                    .opacity(dim ? 0.35 : 1)
                            }
                        }
                    }
                }
                .frame(width: size.width, height: o.size.height, alignment: .topLeading)
            }
        }
        .scrollDisabled(o.size.height <= size.height)
        .background(Color(hex: Chrome.bar))
        .background(OverviewKeys(model: model))
    }
}

private struct BigCap: View {
    let text: String
    let fill: UInt32

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color(hex: Chrome.term))
            .frame(minWidth: 20, minHeight: 20, maxHeight: 20)
            .background(Color(hex: fill), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// One pane of the overview: what it is at in words, over a picture of its screen.
private struct Tile: View {
    @ObservedObject var model: AppModel
    let pane: Pane
    let digit: Int
    let lit: Bool
    let name: String
    @State private var hover = false

    var body: some View {
        let unread = model.unread.contains(pane.id), chip = pane.chip(unread: unread, accent: model.accentHex), here = model.here == pane.id
        let shape = RoundedRectangle(cornerRadius: Chrome.paneRadius)
        PlainButton(action: { model.focusPane(pane.id) }) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        BigCap(text: "\(digit)", fill: lit ? model.accentHex : Chrome.text)
                        Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(hex: Chrome.text)).lineLimit(1)
                    }
                    Text(model.state(of: pane))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: chip.ink))
                        .lineLimit(1)
                    Text(model.matter(of: pane))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(hex: 0xB4B9C7))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.top, 11)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 98)
                .background(Color(hex: pane.needsYou ? 0x2B2418 : unread ? 0x232733 : hover ? 0x1B1E27 : 0x14161D))
                Preview(model: model, id: pane.id)
                    .opacity(0.55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(hex: Chrome.term))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(pane.needsYou ? Color(hex: Chrome.amber) : here ? Color(hex: model.accentHex) : .white.opacity(0.09), lineWidth: pane.needsYou || here ? 2 : 1))
        }
        .onHover { hover = $0 }
        .accessibilityLabel(model.describe(pane.id))
    }
}

/// A pane's newest rows at half size.
private struct Preview: NSViewRepresentable {
    let model: AppModel
    let id: PaneID

    func makeNSView(context: Context) -> NSView {
        guard let conn = model.connection(of: id) else { return NSView() }
        let half = model.metrics.fontSize / 2
        let v = TerminalView(pane: nil, conn: conn, metrics: Metrics.at(half), fonts: TermFonts(size: half), palette: model.palette)
        model.previews[id] = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {}
}

/// Takes the keyboard while the overview is open: digits pick, esc leaves, and nothing reaches a pane.
private struct OverviewKeys: NSViewRepresentable {
    let model: AppModel

    final class Keys: NSView {
        weak var model: AppModel?
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            window?.makeFirstResponder(self)
        }

        override func keyDown(with e: NSEvent) {
            guard let model, !e.isARepeat else { return }
            if e.keyCode == 53 { return model.hideOverview() }
            if let d = e.charactersIgnoringModifiers.flatMap({ Int($0) }), d > 0 { model.digit(d, chord: false) }
        }
    }

    func makeNSView(context: Context) -> Keys {
        let v = Keys()
        v.model = model
        return v
    }

    func updateNSView(_ v: Keys, context: Context) {}
}

// MARK: panes at the edge

/// A pane beside a grown one: its address, name and state, written downwards.
struct Sliver: View {
    @ObservedObject var model: AppModel
    let id: PaneID
    let height: CGFloat

    var body: some View {
        if let p = model.infos[id] {
            let unread = model.unread.contains(id), chip = p.chip(unread: unread, accent: model.accentHex), length = max(height - 52, 0)
            PlainButton(action: { model.focusPane(id) }) {
                VStack(spacing: 10) {
                    KeyCap(text: model.bar.address(of: id)?.text ?? "", lit: model.hints ? .hint : .off)
                    TimelineView(.periodic(from: .now, by: 15)) { _ in
                        HStack(spacing: 10) {
                            Text(p.project ?? cliName(p.cli)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: Chrome.text)).fixedSize()
                            Text(model.state(of: p)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color(hex: chip.ink)).fixedSize()
                            Text(model.matter(of: p)).font(.system(size: 12)).foregroundStyle(Color(hex: Chrome.text2)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(width: length, height: Chrome.sliver, alignment: .leading)
                        .rotationEffect(.degrees(90))
                        .frame(width: Chrome.sliver, height: length)
                    }
                }
                .padding(.top, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(hex: p.needsYou ? 0x2B2418 : unread ? 0x232733 : Chrome.header))
                .overlay {
                    PaneEdge(color: p.needsYou ? Color(hex: Chrome.amber) : Chrome.hairline, width: p.needsYou ? Chrome.paneBorder : 1, outside: Color(hex: Chrome.bar))
                        .allowsHitTesting(false)
                }
            }
            .help(model.describe(id))
            .accessibilityLabel(model.describe(id))
        }
    }
}
