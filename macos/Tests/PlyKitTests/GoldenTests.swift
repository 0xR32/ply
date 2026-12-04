import Foundation
import Testing
@testable import PlyKit

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
let goldenDir = repoRoot.appendingPathComponent("crates/proto/tests/golden")

func golden(_ name: String) throws -> Data {
    try Data(contentsOf: goldenDir.appendingPathComponent(name))
}

func json(_ d: Data) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: d)
}

@Suite struct C2Goldens {
    @Test(arguments: ["attach", "input-raw", "resize", "fetch-history", "ack", "key", "key-composing", "mouse", "paste", "focus"])
    func clientFramesRoundTripByteForByte(name: String) throws {
        let bytes = try golden("c2/\(name).bin")
        let frame = try Frame.decode(bytes)
        #expect(frame.encode() == bytes)
    }

    @Test(arguments: ["snapshot", "delta", "history", "title", "bell", "exit", "paste-rejected", "attach-refused", "clipboard-write"])
    func plydFramesDecode(name: String) throws {
        _ = try Frame.decode(try golden("c2/\(name).bin"))
    }

    @Test func theDocumentedKeyFrameDecodes() throws {
        guard case .key(let k) = try Frame.decode(try golden("c2/key.bin")) else { Issue.record("not a key"); return }
        #expect(k.key == 175)
        #expect(k.mods.rawValue == 0x0305)
        #expect(k.consumedMods == .alt)
        #expect(k.action == .repeat)
        #expect(k.unshiftedCodepoint == 0x78)
        #expect(k.text == "≈")
    }

    @Test func aSnapshotThenADeltaBuildTheReplica() throws {
        guard case .snapshot(let s) = try Frame.decode(try golden("c2/snapshot.bin")) else { Issue.record("not a snapshot"); return }
        let r = Replica()
        try r.apply(snapshot: s)
        #expect(r.cols == s.cols)
        #expect(r.rows == s.rows)
        #expect(r.lines.count == Int(s.rows))
        if case .delta(var d) = try Frame.decode(try golden("c2/delta.bin")) {
            d.seq = s.seq + 1
            d.scrollbackBase = max(d.scrollbackBase, s.scrollbackBase)
            d.lines = d.lines.filter { $0.index < Int32(s.rows) && $0.cells.count <= Int(s.cols) }
            try r.apply(delta: d)
            #expect(r.lastSeq == s.seq + 1)
        }
    }

    @Test func unknownKindsAndLeftoverBytesAreRefused() {
        #expect(throws: C2Error.self) { try Frame.decode(kind: 0x2F, payload: Data()) }
        #expect(throws: C2Error.self) { try Frame.decode(kind: 0x18, payload: Data([1, 0])) }
        #expect(throws: C2Error.self) { try Frame.decode(kind: 0x18, payload: Data([2])) }
    }
}

@Suite struct C1Goldens {
    static let calls: [(String, UInt64, Call)] = {
        let account = ClaudeAccount(email: "someone@example.com", orgId: "00000000-0000-4000-8000-0000000000a2", orgName: "Example Team", plan: "team")
        var settings = Settings()
        settings.accent = .sand
        settings.optionAsMeta = .left
        settings.codexPlanTool = false
        var theme = themeFor(Settings())
        theme.ansi[8] = Rgb(hex: 0x8D93A4)
        let layout = Layout(tabs: [
            Tab(id: 1, name: "project", position: 0, paneIds: [2, 3], focusPaneId: 2, zoomed: false),
            Tab(id: 4, name: "example", position: 1, paneIds: [5], focusPaneId: nil, zoomed: true),
        ], activeTabId: 1)
        return [
            ("account.list", 28, .accountList),
            ("account.switch.any", 30, .accountSwitch(workspaceId: 1, account: nil)),
            ("account.switch", 29, .accountSwitch(workspaceId: 1, account: account)),
            ("codex.account", 31, .codexAccount),
            ("codex.sign_in", 32, .codexSignIn(workspaceId: 1)),
            ("daemon.shutdown", 14, .daemonShutdown(killPanes: false)),
            ("layout.get", 10, .layoutGet(workspaceId: 1)),
            ("layout.save", 11, .layoutSave(workspaceId: 1, layout: layout)),
            ("pane.answer", 6, .paneAnswer(paneId: 2, answer: .no)),
            ("pane.close", 5, .paneClose(paneId: 2, kill: true)),
            ("pane.create", 4, .paneCreate(workspaceId: 1, tabId: 1, cli: .claude, cwd: "/Users/example/project", worktree: WorktreeOption(name: "feature-x"), prompt: "Explain the build")),
            ("pane.list", 3, .paneList(workspaceId: 1)),
            ("pane.resume", 7, .paneResume(paneId: 2)),
            ("session.list", 8, .sessionList(workspaceId: 1, includeClosed: true)),
            ("settings.get", 12, .settingsGet),
            ("settings.set", 13, .settingsSet(settings)),
            ("theme.set", 9, .themeSet(theme)),
            ("usage.get", 15, .usageGet),
            ("workspace.list", 1, .workspaceList),
            ("workspace.open", 2, .workspaceOpen(path: "/Users/example/project")),
        ]
    }()

    @Test func everyRequestMatchesItsGolden() throws {
        for (name, id, call) in Self.calls {
            let expected = try json(try golden("c1/req.\(name).json"))
            let ours = try json(C1.requestLine(id: id, call))
            #expect(ours == expected, "req.\(name)")
        }
    }

    @Test func helloMatchesItsGolden() throws {
        #expect(try json(C1.helloLine(client: "ply-app", appVersion: "0.1.0")) == json(golden("c1/hello.json")))
    }

    @Test func everyServerMessageDecodes() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: goldenDir.appendingPathComponent("c1").path)
        for f in files where f.hasPrefix("res.") || f.hasPrefix("evt.") || f == "welcome.json" {
            let line = try JSONEncoder().encode(try json(try golden("c1/\(f)")))
            let msg = try C1.decodeServer(line)
            if case .evt(.unknown(let e)) = msg { Issue.record("\(f): unknown event \(e)") }
        }
    }

    @Test func typedResultsDecode() throws {
        func r(_ f: String) throws -> JSONValue {
            guard case .res(_, .success(let v)) = try C1.decodeServer(try JSONEncoder().encode(try json(try golden("c1/\(f)"))))
            else { throw C1Error.malformed(f) }
            return v
        }
        _ = try r("res.ok.pane.json").decode(Pane.self)
        _ = try r("res.ok.layout.json").decode(Layout.self)
        _ = try r("res.ok.sessions.json").decode([Session].self)
        _ = try r("res.ok.settings.json").decode(Settings.self)
        _ = try r("res.ok.workspaces.json").decode([Workspace].self)
        _ = try r("res.ok.accounts.json").decode(ClaudeAccounts.self)
        _ = try r("res.ok.codex.json").decode(CodexAccounts.self)
        _ = try r("res.ok.codex.api_key.json").decode(CodexAccounts.self)
        _ = try r("res.ok.usage.json").decode(Usage.self)
    }
}
