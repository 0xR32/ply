import Foundation
import Testing
@testable import PlyKit

let plydBinary = repoRoot.appendingPathComponent("target/debug/plyd")

final class LivePlyd {
    let home: URL
    let process = Process()
    let control: ControlClient

    init() throws {
        home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("plyt-\(getpid())-\(UInt32.random(in: 0...99999))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        process.executableURL = plydBinary
        process.arguments = ["--foreground"]
        var env = ProcessInfo.processInfo.environment
        env["PLY_HOME"] = home.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        control = ControlClient(socketPath: home.appendingPathComponent("run/plyd.sock").path, appVersion: "0.1.0")
        let deadline = Date().addingTimeInterval(10)
        while (try? control.request(.settingsGet)) == nil {
            if Date() > deadline { throw ControlError.transport("plyd did not answer") }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    var dataSocket: String { home.appendingPathComponent("run/data.sock").path }

    func stop() {
        _ = try? control.request(.daemonShutdown(killPanes: true))
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: home)
    }
}

func waitUntil(_ seconds: Double = 10, _ check: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if check() { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return check()
}

@Suite(.serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: plydBinary.path)))
struct AgainstPlyd {
    @Test func aStopEndsPlydForGoodAndLeavesTheRestToTheNext() throws {
        let plyd = try LivePlyd()
        defer { plyd.stop() }
        let lock = plyd.home.appendingPathComponent("plyd.lock").path
        #expect(Launcher.holder(of: lock) == plyd.process.processIdentifier)
        try Launcher.stopPlyd(lock: lock)
        #expect(Launcher.holder(of: lock) == nil)
        #expect(waitUntil { !plyd.process.isRunning })
        #expect(plyd.process.terminationStatus == 0, "else launchd would start it again by itself")
        try Launcher.stopPlyd(lock: lock)
    }

    @Test func aShellPaneRunsTypedInputAndExits() throws {
        let plyd = try LivePlyd()
        defer { plyd.stop() }
        let c = plyd.control
        _ = try c.request(.themeSet(themeFor(Settings())))
        let ws = try c.request(.workspaceList, as: [Workspace].self)
        let workspace = try #require(ws.first)
        let pane = try c.request(.paneCreate(workspaceId: workspace.id, tabId: nil, cli: .shell, cwd: plyd.home.path, worktree: nil, prompt: nil), as: Pane.self)
        #expect(pane.cli == .shell)

        let conn = DataConnection(paneId: pane.id, socketPath: plyd.dataSocket)
        conn.ensureGrid(Geometry(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16))
        #expect(waitUntil { conn.withReplica { $0.hasScreen } })
        #expect(conn.withReplica { ($0.cols, $0.rows) } == (80, 24))

        conn.send(.paste(allowUnsafe: false, text: "echo ply-native-$((40+2))"))
        conn.send(.key(KeyEvent(key: 58)))
        #expect(waitUntil { conn.withReplica { $0.screenText().contains { $0.contains("ply-native-42") && !$0.contains("$((") } } })

        conn.ensureGrid(Geometry(cols: 100, rows: 30, cellWidth: 8, cellHeight: 16))
        #expect(waitUntil { conn.withReplica { $0.cols == 100 && $0.rows == 30 } })

        conn.send(.paste(allowUnsafe: false, text: "exit 3"))
        conn.send(.key(KeyEvent(key: 58)))
        #expect(waitUntil { conn.exitCode == 3 })
        conn.close()

        _ = try c.request(.paneClose(paneId: pane.id, kill: false))
        let left = try c.request(.paneList(workspaceId: workspace.id), as: [Pane].self)
        #expect(left.isEmpty)
    }

    @Test func eventsArriveOnTheStream() throws {
        let plyd = try LivePlyd()
        defer { plyd.stop() }
        let c = plyd.control
        _ = try c.request(.themeSet(themeFor(Settings())))
        let seen = Locked<[Event]>([])
        let connected = Locked(false)
        c.streamEvents(onConnect: { connected.set(true) }, onEvent: { e in seen.mutate { $0.append(e) } })
        #expect(waitUntil { connected.get() })
        let workspace = try #require(try c.request(.workspaceList, as: [Workspace].self).first)
        let pane = try c.request(.paneCreate(workspaceId: workspace.id, tabId: nil, cli: .shell, cwd: plyd.home.path, worktree: nil, prompt: nil), as: Pane.self)
        #expect(waitUntil { seen.get().contains { if case .paneAdded(let p) = $0 { p.id == pane.id } else { false } } })
        _ = try c.request(.paneClose(paneId: pane.id, kill: true))
        #expect(waitUntil { seen.get().contains { if case .paneRemoved(let id) = $0 { id == pane.id } else { false } } })
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&value) } }
}
