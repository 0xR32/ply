import Darwin
import Foundation

public enum Paths {
    /// `PLY_HOME`, else `~/Library/Application Support/ply`.
    public static var dataDir: URL {
        if let home = ProcessInfo.processInfo.environment["PLY_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ply")
    }

    public static var controlSocket: URL { dataDir.appendingPathComponent("run/plyd.sock") }
    public static var dataSocket: URL { dataDir.appendingPathComponent("run/data.sock") }
    public static var logDir: URL {
        if let home = ProcessInfo.processInfo.environment["PLY_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home).appendingPathComponent("logs")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ply")
    }
}

public enum SocketError: Error, CustomStringConvertible {
    case pathTooLong(String)
    case system(String, Int32)
    case closed
    case lineTooLong

    public var description: String {
        switch self {
        case .pathTooLong(let p): "socket path too long: \(p)"
        case let .system(what, e): "\(what): \(String(cString: strerror(e)))"
        case .closed: "the connection closed"
        case .lineTooLong: "a line passed the 1 MiB cap"
        }
    }
}

/// A connected Unix stream socket with blocking reads and writes; one reader thread at a time.
public final class UnixSocket: @unchecked Sendable {
    private var fd: Int32
    private var buffer = [UInt8]()
    private var start = 0
    private let lock = NSLock()

    /// Connects to `path`. errors: a path over 103 bytes, or the connect failing (nothing listening).
    public init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { throw SocketError.system("socket", errno) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw SocketError.pathTooLong(path)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if ok != 0 {
            let e = errno
            close(fd)
            throw SocketError.system("connect \(path)", e)
        }
    }

    deinit { shutdownAndClose() }

    public func shutdownAndClose() {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
            fd = -1
        }
    }

    /// Writes every byte. errors: the connection gone.
    public func write(_ data: Data) throws {
        lock.lock()
        let f = fd
        lock.unlock()
        if f < 0 { throw SocketError.closed }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(f, raw.baseAddress! + off, raw.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system("write", errno)
                }
                off += n
            }
        }
    }

    private func fill() throws {
        if start > 0 && start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        }
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                return
            }
            if n == 0 { throw SocketError.closed }
            if errno == EINTR { continue }
            throw SocketError.system("read", errno)
        }
    }

    /// Reads one `\n`-terminated line without its newline. errors: closed, or a line over `cap` bytes.
    public func readLine(cap: Int = C1.maxLineBytes) throws -> Data {
        var scanned = 0
        while true {
            if let nl = buffer[(start + scanned)...].firstIndex(of: 0x0A) {
                let line = Data(buffer[start..<nl])
                start = nl + 1
                compact()
                return line
            }
            scanned = buffer.count - start
            if scanned > cap { throw SocketError.lineTooLong }
            try fill()
        }
    }

    /// Reads exactly `n` bytes. errors: the connection closing first.
    public func readExactly(_ n: Int) throws -> Data {
        while buffer.count - start < n { try fill() }
        let out = Data(buffer[start..<start + n])
        start += n
        compact()
        return out
    }

    private func compact() {
        if start > 1 << 20 {
            buffer.removeFirst(start)
            start = 0
        }
    }
}
