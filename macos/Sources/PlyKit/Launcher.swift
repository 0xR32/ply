import Foundation

public enum Launcher {
    /// `PLY_PLYD`, else the bundle's plyd beside this executable, else the checkout's release or debug build.
    static func findPlyd() -> URL? {
        let env = ProcessInfo.processInfo.environment
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
        let candidates: [URL?] = [
            env["PLY_PLYD"].map { URL(fileURLWithPath: $0) },
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("plyd"),
            repo.appendingPathComponent("target/release/plyd"),
            repo.appendingPathComponent("target/debug/plyd"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func answers(_ path: String) -> Bool {
        (try? UnixSocket(path: path))?.shutdownAndClose() != nil
    }

    /// The plyd that holds `lock`, nil when none runs.
    static func holder(of lock: String) -> pid_t? {
        let fd = open(lock, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { return nil }
        let pid = (try? String(contentsOfFile: lock, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return pid.flatMap { $0 > 1 ? $0 : nil }
    }

    /// Ends the running plyd as `launchctl kill TERM` does, and waits until launchd has noticed, which starts no other before.
    static func stopPlyd(lock: String) throws {
        guard let pid = holder(of: lock) else { return }
        if kill(pid, SIGTERM) != 0, errno != ESRCH { throw SocketError.system("stopping plyd", errno) }
        let deadline = Date().addingTimeInterval(15)
        while kill(pid, 0) == 0 {
            if Date() > deadline { throw ControlError.transport("plyd (pid \(pid)) did not stop within 15 s") }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Replaces the running plyd by this app's. launchd takes a while to start a plyd it does not know yet, hence the longer wait.
    public static func restartPlyd() throws {
        try stopPlyd(lock: Paths.dataDir.appendingPathComponent("plyd.lock").path)
        try ensurePlyd(within: 60)
    }

    /// Makes sure plyd answers: with `PLY_HOME` a detached `plyd --foreground`, else `plyd install-agent`; then waits up to `seconds`.
    public static func ensurePlyd(within seconds: Double = 10) throws {
        let sock = Paths.controlSocket.path
        if answers(sock) { return }
        guard let plyd = findPlyd() else {
            throw ControlError.transport("plyd is not built (cargo build --release -p ply-daemon -p ply-hook)")
        }
        let p = Process()
        p.executableURL = plyd
        let devnull = FileHandle.nullDevice
        p.standardInput = devnull
        p.standardOutput = devnull
        p.standardError = devnull
        if ProcessInfo.processInfo.environment["PLY_HOME"]?.isEmpty == false {
            p.arguments = ["--foreground"]
            try p.run()
            Log.info("started plyd in the foreground: \(plyd.path)")
        } else {
            let out = Pipe()
            p.arguments = ["install-agent"]
            p.standardOutput = out
            p.standardError = out
            try p.run()
            p.waitUntilExit()
            let report = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if p.terminationStatus != 0 {
                throw ControlError.transport("plyd install-agent failed (\(p.terminationStatus)): \(report)")
            }
            Log.info("plyd install-agent: \(report.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if answers(sock) { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw ControlError.transport("plyd did not answer on \(sock) within \(Int(seconds)) s")
    }
}

/// What a restart of plyd stops for good, nil when nothing.
public func restartStops(_ panes: [Pane]) -> String? {
    let turns = panes.count { $0.cli != .shell && ($0.status == .running || $0.needsYou) }
    let shells = panes.count { $0.cli == .shell && ![.exited, .lost].contains($0.status) }
    let lines = [
        turns == 0 ? nil : turns == 1 ? "1 agent stops in the middle of its turn. Its conversation comes back, the turn does not."
            : "\(turns) agents stop in the middle of their turns. Their conversations come back, the turns do not.",
        shells == 0 ? nil : shells == 1 ? "What runs in the shell ends." : "What runs in the \(shells) shells ends.",
    ].compactMap { $0 }
    return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
}
