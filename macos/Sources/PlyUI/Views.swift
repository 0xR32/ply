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
            .ignoresSafeArea()
        }
        .background(Color(hex: Chrome.bar))
        .overlay(alignment: .bottom) {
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
                    .padding(.bottom, 18)
                    .padding(.horizontal, 40)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.notice)
        .sheet(item: $model.sheet) { target in
            NewPaneSheet(model: model, f: model.form, target: target)
        }
        .preferredColorScheme(.dark)
    }
}

/// A one-pixel line at the screen's scale.
struct Hairline: View {
    var vertical: Bool
    @Environment(\.displayScale) private var scale

    var body: some View {
        Rectangle()
            .fill(Chrome.hairline)
            .frame(width: vertical ? 1 / scale : nil, height: vertical ? nil : 1 / scale)
    }
}

// MARK: the top bar

struct TopBar: View {
    @ObservedObject var model: AppModel
    var trafficLights: Bool

    var body: some View {
        let all = model.allPanes
        let counts = [(Cli.claude, "claude"), (.codex, "codex"), (.shell, shellName)]
            .map { cli, name in (all.filter { $0.cli == cli }.count, name) }
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }
            .joined(separator: " · ")
        let waiting = all.filter(\.needsYou).count
        HStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(model.tabs.indices, id: \.self) { i in
                    if i > 0 {
                        let lit = [i - 1, i].contains(model.active) || [i - 1, i].contains(model.hoverTab ?? -1)
                        Hairline(vertical: true).frame(height: 14).opacity(lit ? 0 : 1)
                    }
                    TabItem(model: model, index: i)
                }
            }
            Button { model.openNewPane(.tab) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color(hex: Chrome.text3))
            .help("New Tab (⌘T)")
            Spacer(minLength: 12)
            if !counts.isEmpty {
                Text(counts)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: Chrome.text3))
                    .lineLimit(1)
                    .padding(.trailing, 8)
            }
            if waiting > 0 {
                Button { model.nextWaiting() } label: {
                    HStack(spacing: 5) {
                        Text(waiting == 1 ? "1 needs you" : "\(waiting) need you")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                        Text("⌘J").font(.system(size: 10)).opacity(0.6)
                    }
                    .foregroundStyle(Color(hex: Chrome.amber))
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Color(hex: Chrome.amber, 0.13), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Go to the next pane that needs you")
                .padding(.trailing, 6)
            }
            AccountChips(model: model)
        }
        .padding(.leading, trafficLights ? Chrome.barLeading : 10)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
        .background(Color(hex: Chrome.bar))
    }
}

struct TabItem: View {
    @ObservedObject var model: AppModel
    let index: Int

    var body: some View {
        let ids = model.tabs[index]
        let panes = ids.compactMap { model.infos[$0] }
        let active = index == model.active
        let hover = model.hoverTab == index
        let name = model.tabNames.indices.contains(index) && !model.tabNames[index].isEmpty
            ? model.tabNames[index]
            : panes.first.map { $0.project ?? URL(fileURLWithPath: $0.cwd).lastPathComponent } ?? "Tab \(index + 1)"
        Button { model.showTab(index) } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(hex: tabDot(panes, accent: model.accentHex)))
                    .frame(width: 6, height: 6)
                Text(name)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .foregroundStyle(Color(hex: active ? Chrome.text : Chrome.text2))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if ids.count > 1 {
                    Text("\(ids.count)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: Chrome.text3))
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 72, idealWidth: 150, maxWidth: 150, minHeight: 24, maxHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(active ? 0.09 : hover ? 0.04 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { model.hoverTab = $0 ? index : model.hoverTab == index ? nil : model.hoverTab }
        .help(index < 9 ? "\(name) (⌘\(index + 1))" : name)
    }
}

struct AccountChips: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            if let a = model.accounts {
                chip(
                    dot: a.signingIn != nil ? Chrome.amber : a.current.map { ["team", "enterprise"].contains($0.plan ?? "") ? model.accentHex : Chrome.mint } ?? Chrome.idle,
                    text: a.signingIn != nil ? "Signing in to Claude…" : a.current?.email ?? "Claude signed out"
                )
            }
            if let c = model.codex {
                chip(
                    dot: c.signingIn != nil ? Chrome.amber : c.current == nil ? Chrome.idle : Chrome.mint,
                    text: c.signingIn != nil ? "Signing in to Codex…" : c.current.map { "Codex · \($0.apiKey ? "API key" : $0.email ?? "ChatGPT")" } ?? "Codex signed out"
                )
            }
        }
    }

    private func chip(dot: UInt32, text: String) -> some View {
        Button { AccountMenu.show(model) } label: {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: dot)).frame(width: 6, height: 6)
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: Chrome.text2))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200, alignment: .leading)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Accounts (⌘⇧A)")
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

// MARK: panes

struct PaneGrid: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let cs = model.controllers
        Group {
            if cs.isEmpty {
                VStack(spacing: 10) {
                    Text("No panes")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: Chrome.text2))
                    Button("New Tab") { model.openNewPane(.tab) }
                        .keyboardShortcut("t", modifiers: .command)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.zoomed, cs.indices.contains(model.focused) {
                PaneView(c: cs[model.focused], model: model)
            } else if cs.count == 4 {
                VStack(spacing: Chrome.gutter) {
                    row(Array(cs[0..<2]))
                    row(Array(cs[2..<4]))
                }
            } else {
                row(cs)
            }
        }
    }

    private func row(_ cs: [PaneController]) -> some View {
        HStack(spacing: Chrome.gutter) {
            ForEach(cs, id: \.paneId) { c in
                PaneView(c: c, model: model)
            }
        }
    }
}

struct PaneView: View {
    @ObservedObject var c: PaneController
    let model: AppModel

    var body: some View {
        let edge: UInt32? = c.shown?.needsYou == true ? Chrome.amber : c.focused && model.controllers.count > 1 ? model.accentHex : nil
        VStack(spacing: 0) {
            PaneHeader(c: c, accent: model.accentHex)
                .onTapGesture(count: 2) {
                    model.setFocus(c.position)
                    model.toggleZoom()
                }
                .onTapGesture { c.clicked() }
            if c.findOpen { FindBar(c: c) }
            TerminalHost(c: c)
        }
        .frame(minWidth: 120, maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        .overlay { card(edge.map { Color(hex: $0) }).allowsHitTesting(false) }
    }

    /// Rounds the pane by painting the gutter over its corners, which also covers the AppKit terminal beneath.
    @ViewBuilder private func card(_ edge: Color?) -> some View {
        let gutter = Color(hex: Chrome.bar)
        let width = edge == nil ? 1 : Chrome.paneBorder
        if #available(macOS 26, *) {
            let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(Chrome.paneRadius)), isUniform: true)
            ZStack {
                Rectangle().subtracting(shape).fill(gutter)
                shape.stroke(edge ?? Chrome.hairline, lineWidth: width).padding(width / 2)
            }
        } else {
            let shape = RoundedRectangle(cornerRadius: Chrome.paneRadius, style: .continuous)
            ZStack {
                Rectangle().subtracting(shape).fill(gutter)
                shape.strokeBorder(edge ?? Chrome.hairline, lineWidth: width)
            }
        }
    }
}

struct PaneHeader: View {
    @ObservedObject var c: PaneController
    let accent: UInt32

    var body: some View {
        let p = c.shown
        HStack(spacing: 8) {
            Text("\(c.position + 1)")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(c.focused ? Color(hex: Chrome.term) : Color(hex: Chrome.text3))
                .frame(width: 15, height: 15)
                .background(RoundedRectangle(cornerRadius: 3).fill(c.focused ? Color(hex: accent) : Color.white.opacity(0.07)))
            Text(p?.project ?? c.displayTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: c.focused ? Chrome.text : Chrome.text2))
                .lineLimit(1)
            if let where_ = location(p) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .medium))
                    Text(where_).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: Chrome.text3))
            }
            Spacer(minLength: 6)
            if let n = c.scrolledBy {
                Button { c.term.scrollToLive() } label: {
                    Text("↑ \(n) \(n == 1 ? "line" : "lines")")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: accent))
                }
                .buttonStyle(.plain)
                .help("Back to the live screen")
            }
            if let pr = p?.progress, pr.total > 0 {
                HStack(spacing: 5) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.1))
                            Capsule().fill(Color(hex: accent)).frame(width: g.size.width * min(CGFloat(pr.done) / CGFloat(pr.total), 1))
                        }
                    }
                    .frame(width: 44, height: 3)
                    Text("\(pr.done)/\(pr.total)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: Chrome.text3))
                }
                .help(pr.current ?? "")
            }
            if let p, p.cli != .shell {
                Text([p.cli.rawValue, p.modelSeen].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: Chrome.text3))
                    .lineLimit(1)
            }
            if let p {
                let chip = p.chip
                let color = Color(hex: chip.color ?? accent)
                HStack(spacing: 4) {
                    Circle().fill(color).frame(width: 5, height: 5)
                    Text(chip.label).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(color)
                .padding(.horizontal, 6)
                .frame(height: 17)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .help(p.detail ?? "")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Color(hex: c.focused ? Chrome.headerFocus : Chrome.header), ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Hairline(vertical: false) }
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
        .overlay(alignment: .bottom) { Hairline(vertical: false) }
    }
}
