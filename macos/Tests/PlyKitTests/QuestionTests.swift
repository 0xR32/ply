import Testing
@testable import PlyKit

/// Claude Code 2.1.282 asking for a Write, 80 × 24, as `claude-session.bytes` replays it.
private let write = """
 ▐▛███▛█   Claude Code v2.1.282

❯ create a file named b.txt containing hi

⏺ Write(b.txt)

────────────────────────────────────────────────────────────────────────────────
 Create file
 b.txt
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
  1 hi
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 Do you want to create b.txt?
 ❯ 1. Yes
   2. Yes, and switch to accept edits (auto-approve file edits and common file
      commands) for this session (shift+tab)
   3. No

 Esc to cancel · Tab to amend
  ⏸ manual mode on · ← 1 agent
"""

/// Codex 0.156.1 asking for an edit, 120 × 40, as `codex-session.bytes` replays it.
private let edit = """
• Added a.txt (+1 -0)
    1 +hi


  Would you like to make the following edits?

  Description: Apply proposed file edits
  Destination:
  /Users/example/code/ledger/a.txt


› 1. Yes, proceed (y)
  2. Yes, and don't ask again for these files (a)
  3. No, and tell Codex what to do differently (esc)

  Press enter to confirm or esc to cancel
"""

private func read(_ s: String) -> Question? { question(on: s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)) }

struct QuestionTests {
    @Test func aClaudeDialogIsItsTitleItsMatterAndItsQuestion() throws {
        let q = try #require(read(write))
        #expect(q.head == "Create file")
        #expect(q.body == ["b.txt", " 1 hi"])
        #expect(q.ask == "Do you want to create b.txt?")
        #expect(q.options == ["Yes", "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session (shift+tab)", "No"])
        #expect(q.plainYes)
    }

    @Test func aCodexDialogAsksFirstAndExplainsBelow() throws {
        let q = try #require(read(edit))
        #expect(q.head == "")
        #expect(q.body == ["Description: Apply proposed file edits", "Destination:", "/Users/example/code/ledger/a.txt"])
        #expect(q.ask == "Would you like to make the following edits?")
        #expect(q.options.first == "Yes, proceed (y)")
        #expect(q.plainYes)
    }

    @Test func aQuestionMayWrap() throws {
        let q = try #require(read(write.replacingOccurrences(of: " Do you want to create b.txt?", with: " Do you want to create\n src/a/very/long/name.txt?")))
        #expect(q.ask == "Do you want to create src/a/very/long/name.txt?")
        #expect(q.body == ["b.txt", " 1 hi"])
    }

    @Test(arguments: ["Yes, and switch to auto mode", "Yes, clear context and auto-accept edits", "No", "Yes, implement this plan", "Yes, always", "Allow for this session"])
    func aFirstOptionThatGrantsMoreIsNoPlainYes(_ first: String) throws {
        #expect(try #require(read(write.replacingOccurrences(of: "❯ 1. Yes", with: "❯ 1. \(first)"))).plainYes == false)
    }

    @Test func aDialogWhoseTopIsOffTheScreenIsNoPlainYes() throws {
        let rows = write.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let q = try #require(question(on: Array(rows[8...])))
        #expect(q.cut)
        #expect(!q.plainYes)
    }

    @Test func onlyAnOpenDialogIsAQuestion() {
        #expect(read("") == nil)
        #expect(read(write.replacingOccurrences(of: " Esc to cancel · Tab to amend", with: "")) == nil, "a dialog says how to leave it")
        #expect(read(write.replacingOccurrences(of: "❯ 1.", with: "  1.")) == nil, "a dialog marks one option")
        #expect(read(write.replacingOccurrences(of: "Do you want to create b.txt?", with: "Here is the plan:")) == nil)
        #expect(read("Do you want to go on?\n1. Yes\n2. No\n\nI can also stop here. Esc to cancel works too.") == nil)
        #expect(read(write + "\n\n⏺ Done.\n\n❯ next\n" + String(repeating: "\nmore output", count: 6)) == nil, "output below it means the dialog is gone")
    }

    @Test func aStatusLineMayStandUnderIt() {
        #expect(read(write + "\n  Opus 5.5 (1M context) · xhigh\n  43k/1.0M 4% │ $0.17 │ week 88%") != nil)
    }

    @Test func theNewestOfTwoDialogsCounts() throws {
        #expect(try #require(read(write + "\n" + edit)).ask == "Would you like to make the following edits?")
    }
}
