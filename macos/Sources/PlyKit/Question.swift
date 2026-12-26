import Foundation

/// A permission dialog read off a pane's screen, so that it can be shown and answered elsewhere.
public struct Question: Equatable, Sendable {
    /// The dialog's title, such as "Bash command"; empty for Codex, which has none.
    public var head = ""
    /// The command, file or diff it is about, without its frames.
    public var body: [String] = []
    /// The sentence that asks.
    public var ask = ""
    public var options: [String] = []
    /// The dialog's top is above the screen.
    public var cut = false

    private static let plain: Set<String> = ["Yes", "Yes, proceed", "Yes, just this once", "Yes, grant these permissions for this turn"]

    /// Whether `pane.answer` with yes, which takes the first option, allows this once and nothing more.
    public var plainYes: Bool {
        guard !cut, let first = options.first else { return false }
        return Self.plain.contains(first.replacing(#/ \([a-z]\)$/#, with: ""))
    }
}

/// The newest dialog open on `screen`; nil unless it asks "Do you want…" or "Would you like…", marks one numbered option and says how to leave it.
public func question(on screen: [String]) -> Question? {
    let rows = screen.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │")) }
    let numbered = rows.map { $0.wholeMatch(of: #/([❯›]\s*)?(\d)\.\s+(\S.*)/#) }
    guard let first = numbered.lastIndex(where: { $0?.2 == "1" }) else { return nil }
    var q = Question(), marks = 0, end = first
    while end < rows.count, !rows[end].isEmpty {
        if let m = numbered[end] {
            guard m.2 == "\(q.options.count + 1)" else { return nil }
            q.options.append(String(m.3))
            marks += m.1 == nil ? 0 : 1
        } else {
            q.options[q.options.count - 1] += " " + rows[end]
        }
        end += 1
    }
    let below = rows[end...].filter { !$0.isEmpty }
    guard marks == 1, q.options.count > 1, below.count <= 8, below.first?.localizedCaseInsensitiveContains("esc to") == true,
          let ask = rows[..<first].lastIndex(where: { $0.hasPrefix("Do you want") || $0.hasPrefix("Would you like") }) else { return nil }
    var under = ask + 1
    q.ask = rows[ask]
    while !q.ask.hasSuffix("?"), under < first, !rows[under].isEmpty {
        q.ask += " " + rows[under]
        under += 1
    }
    let explained = matter(screen[under..<first])
    if !explained.isEmpty {
        q.body = explained
        return q
    }
    let top = rows[..<ask].lastIndex { $0.count > 9 && $0.allSatisfy { "─━═".contains($0) } }
    q.cut = top == nil
    q.body = matter(screen[(top.map { $0 + 1 } ?? 0)..<ask])
    if !q.cut, !q.body.isEmpty { q.head = q.body.removeFirst() }
    q.body = matter(q.body[...])
    return q
}

/// The rows without frames, their common indent and the blank rows around them.
private func matter(_ rows: ArraySlice<String>) -> [String] {
    var out = rows.filter { !($0.contains("╌") && $0.allSatisfy { "╌ ".contains($0) }) }
        .map { String($0.reversed().drop { " │".contains($0) }.reversed()) }
    while out.first?.isEmpty == true { out.removeFirst() }
    while out.last?.isEmpty == true { out.removeLast() }
    let indent = out.filter { !$0.isEmpty }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
    return out.map { String($0.dropFirst(indent)) }
}
