import Foundation

public enum ControlError: Error, CustomStringConvertible {
    case refused(ErrorBody)
    case transport(String)
    case versionMismatch(UInt16)

    public var description: String {
        switch self {
        case .refused(let e): e.msg
        case .transport(let s): "plyd: \(s)"
        case .versionMismatch(let v): "plyd speaks C1 version \(v), the app \(C1.protocolVersion)"
        }
    }

    public var code: ErrorCode? {
        if case .refused(let e) = self { return e.code }
        return nil
    }
}

/// C1 over `run/plyd.sock`: one connection per request, and a long-lived event stream.
public final class ControlClient: @unchecked Sendable {
    public let socketPath: String
    public let appVersion: String

    public init(socketPath: String = Paths.controlSocket.path, appVersion: String) {
        self.socketPath = socketPath
        self.appVersion = appVersion
    }

    private func handshake(_ sock: UnixSocket, client: String) throws {
        try sock.write(C1.helloLine(client: client, appVersion: appVersion))
        switch try C1.decodeServer(try sock.readLine()) {
        case let .welcome(v, _):
            if v != C1.protocolVersion { throw ControlError.versionMismatch(v) }
        case .res(_, .failure(let e)):
            throw ControlError.refused(e)
        default:
            throw ControlError.transport("no welcome")
        }
    }

    /// Sends one call on a fresh connection and waits for its answer; blocks, so never on the main thread.
    public func request(_ call: Call) throws -> JSONValue {
        do {
            let sock = try UnixSocket(path: socketPath)
            defer { sock.shutdownAndClose() }
            try handshake(sock, client: "ply-app-request")
            try sock.write(C1.requestLine(id: 1, call))
            while true {
                if case let .res(id, result) = try C1.decodeServer(try sock.readLine()), id == 1 {
                    switch result {
                    case .success(let v): return v
                    case .failure(let e): throw ControlError.refused(e)
                    }
                }
            }
        } catch let e as ControlError {
            throw e
        } catch {
            throw ControlError.transport("\(error)")
        }
    }

    public func request<T: Decodable>(_ call: Call, as: T.Type) throws -> T {
        let v = try request(call)
        do {
            return try v.decode(T.self)
        } catch {
            throw ControlError.transport("unreadable \(call.method) answer: \(error)")
        }
    }

    /// Reads events on a thread of its own, reconnecting after 100 ms doubling to 2 s; `onConnect` runs after each handshake.
    public func streamEvents(onConnect: @escaping @Sendable () -> Void, onEvent: @escaping @Sendable (Event) -> Void) {
        let thread = Thread { [self] in
            var delay = 0.1
            while true {
                do {
                    let sock = try UnixSocket(path: socketPath)
                    try handshake(sock, client: "ply-app")
                    delay = 0.1
                    onConnect()
                    while true {
                        if case .evt(let e) = try C1.decodeServer(try sock.readLine()) { onEvent(e) }
                    }
                } catch {
                    Log.info("event stream: \(error)")
                }
                Thread.sleep(forTimeInterval: delay)
                delay = min(delay * 2, 2)
            }
        }
        thread.name = "c1-events"
        thread.start()
    }
}

public enum Log {
    private static let queue = DispatchQueue(label: "ply.log")
    nonisolated(unsafe) private static var handle: FileHandle?

    public static func open() {
        let dir = Paths.logDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        let f = dir.appendingPathComponent("app.\(day.string(from: Date()))")
        if !FileManager.default.fileExists(atPath: f.path) { FileManager.default.createFile(atPath: f.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: f)
        _ = try? handle?.seekToEnd()
    }

    public static func info(_ s: String) { write("INFO", s) }
    public static func warn(_ s: String) { write("WARN", s) }
    public static func error(_ s: String) { write("ERROR", s) }

    private static func write(_ level: String, _ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(level) \(s)\n"
        queue.async { handle?.write(Data(line.utf8)) }
    }
}
