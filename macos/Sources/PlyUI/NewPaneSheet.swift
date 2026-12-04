import AppKit
import PlyKit
import SwiftUI

final class NewPaneForm: ObservableObject {
    let start: String
    @Published var cli: Cli = .claude
    @Published var dir: String
    @Published var worktree = false
    @Published var name = ""
    @Published var prompt = ""
    @Published var listOpen = false
    @Published var highlight = 0
    @Published var error: String?
    @Published var pending = false

    init(start: String) {
        self.start = start
        dir = Directories.tilde(start)
    }
}

/// ⌘N and ⌘T: the CLI, the folder it starts in, Claude Code's worktree and a first prompt.
struct NewPaneSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var f: NewPaneForm
    let target: NewPaneTarget

    private var suggestions: [Directories.Suggestion] {
        Directories.suggest(f.dir, start: f.start, recents: model.recents, repos: model.repos ?? [])
    }

    var body: some View {
        let rows = f.listOpen ? suggestions : []
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(target == .pane ? "New Pane" : "New Tab").font(.headline)
                Text("Model and effort are chosen inside the session.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            Form {
                Picker("Agent", selection: $f.cli) {
                    Text("Claude Code").tag(Cli.claude)
                    Text("Codex").tag(Cli.codex)
                    Text("Shell").tag(Cli.shell)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Directory")
                    HStack(spacing: 6) {
                        KeyField(
                            text: $f.dir, placeholder: "Search folders and repositories, or type a path",
                            onChange: { _ in
                                f.listOpen = true
                                f.highlight = 0
                            },
                            onUp: { move(-1) },
                            onDown: { move(1) },
                            onReturn: { take(f.highlight) },
                            onEscape: {
                                guard f.listOpen else { return false }
                                f.listOpen = false
                                return true
                            }
                        )
                        Button("Browse…", action: browse)
                    }
                    if !rows.isEmpty { suggestionList(rows) }
                }
                if f.cli == .claude {
                    Toggle(isOn: $f.worktree) {
                        Text("Run in a Claude Code worktree")
                        Text(f.worktree && !f.name.trimmingCharacters(in: .whitespaces).isEmpty ? "claude --worktree \(f.name.trimmingCharacters(in: .whitespaces))" : "Claude Code creates and tracks it")
                    }
                    if f.worktree {
                        TextField("Worktree name", text: $f.name, prompt: Text("my-feature"))
                    }
                }
                if f.cli != .shell {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("First prompt")
                        TextEditor(text: $f.prompt)
                            .font(.system(size: 12))
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .frame(height: 64)
                            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                            .overlay(alignment: .topLeading) {
                                if f.prompt.isEmpty {
                                    Text("What should it work on?")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.tertiary)
                                        .padding(.leading, 9)
                                        .padding(.top, 4)
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack(spacing: 8) {
                if let error = f.error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(Color(hex: Chrome.red))
                        .lineLimit(2)
                }
                Spacer()
                if f.pending { ProgressView().controlSize(.small) }
                Button("Cancel") { model.closeSheet() }
                    .keyboardShortcut(.cancelAction)
                Button(f.pending ? "Opening…" : target == .pane ? "Open Pane" : "Open Tab", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(f.pending)
                    .help("⌘⏎")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .tint(Color(hex: model.accentHex))
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func suggestionList(_ rows: [Directories.Suggestion]) -> some View {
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
        if !f.listOpen {
            guard by > 0, n > 0 else { return false }
            f.listOpen = true
            f.highlight = 0
            return true
        }
        if n > 0 { f.highlight = ((f.highlight + by) % n + n) % n }
        return true
    }

    private func take(_ i: Int) -> Bool {
        let rows = suggestions
        guard f.listOpen, rows.indices.contains(i) else { return false }
        f.dir = rows[i].path
        f.listOpen = false
        return true
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: Directories.expand(f.dir.trimmingCharacters(in: .whitespaces).isEmpty ? f.start : f.dir))
        if panel.runModal() == .OK, let url = panel.url {
            f.dir = Directories.tilde(url.path)
            f.listOpen = false
        }
    }

    private func submit() {
        guard !f.pending else { return }
        let cwd = Directories.expand(f.dir.trimmingCharacters(in: .whitespaces))
        let wt = f.name.trimmingCharacters(in: .whitespaces)
        if !cwd.hasPrefix("/") {
            f.error = "The directory must be an absolute path or start with ~"
        } else if f.cli == .claude && f.worktree && wt.isEmpty {
            f.error = "Name the worktree, or turn it off"
        } else if target == .pane && model.controllers.count >= maxPanesPerTab {
            f.error = "This tab has 4 panes — ⌘T opens a new tab"
        } else if model.workspaceId == nil {
            f.error = "plyd has not loaded a workspace yet"
        } else {
            f.error = nil
            f.pending = true
            let first = f.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            model.createPane(target: target, cli: f.cli, cwd: cwd, worktree: f.cli == .claude && f.worktree ? wt : nil,
                             prompt: f.cli != .shell && !first.isEmpty ? first : nil) { e in
                f.pending = false
                f.error = e
            }
        }
    }
}
