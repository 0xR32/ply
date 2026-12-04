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

    /// Makes sure plyd answers: with `PLY_HOME` a detached `plyd --foreground`, else `plyd install-agent`; then waits up to 10 s.
    public static func ensurePlyd() throws {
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
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if answers(sock) { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw ControlError.transport("plyd did not answer on \(sock) within 10 s")
    }
}
