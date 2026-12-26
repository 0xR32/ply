import Foundation

/// One pane's C2 attachment, read on a thread of its own into a `Replica` behind a lock.
public final class DataConnection: @unchecked Sendable {
    public let paneId: PaneID
    private let socketPath: String
    private let lock = NSLock()
    private let replicaStore = Replica()
    private var socket: UnixSocket?
    private var grid: Geometry?
    private var closed = false
    private var wantFocus = false
    private var focusSent: Bool?
    private var dirty = false
    private var historyPending = false
    private var historyExhausted: UInt64?
    private var titleStore = ""
    private var exitStore: Int32?

    private var wakeStore: (@Sendable () -> Void)?

    /// Runs on the main queue when new frames were applied since the last wake was consumed.
    public var onWake: (@Sendable () -> Void)? {
        get { lock.withLock { wakeStore } }
        set { lock.withLock { wakeStore = newValue } }
    }

    public init(paneId: PaneID, socketPath: String = Paths.dataSocket.path) {
        self.paneId = paneId
        self.socketPath = socketPath
    }

    /// Runs `body` with the replica locked; keep it short, the reader thread waits.
    public func withReplica<T>(_ body: (Replica) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(replicaStore)
    }

    public var title: String { lock.withLock { titleStore } }
    public var exitCode: Int32? { lock.withLock { exitStore } }

    /// Clears the wake flag; the next applied frame wakes again.
    public func consumeWake() { lock.withLock { dirty = false } }

    /// Whether a size was set, so that the pane is attached or about to be.
    public var sized: Bool { lock.withLock { grid != nil } }

    /// Attaches on the first call, sends RESIZE when the grid changes later.
    public func ensureGrid(_ g: Geometry) {
        lock.lock()
        if grid == g {
            lock.unlock()
            return
        }
        let first = grid == nil
        grid = g
        lock.unlock()
        if first {
            let t = Thread { [self] in run() }
            t.name = "c2-pane-\(paneId)"
            t.start()
        } else {
            send(.resize(g))
        }
    }

    public func send(_ frame: Frame) {
        let s = lock.withLock { socket }
        do {
            try s?.write(frame.encode())
        } catch {
            Log.info("pane \(paneId): C2 write failed, the reader re-attaches: \(error)")
        }
    }

    /// Asks for the page of scrollback around absolute `line`, one request at a time.
    public func fetchHistory(around line: UInt64) {
        let start: UInt64? = lock.withLock {
            let base = replicaStore.scrollbackBase
            let s = max(line > UInt64(C2.maxHistoryRows / 2) ? line - UInt64(C2.maxHistoryRows / 2) : 0, base)
            if historyExhausted == s || historyPending { return nil }
            historyPending = true
            return s
        }
        if let start { send(.fetchHistory(start: start, count: C2.maxHistoryRows)) }
    }

    /// Asks for the first scrollback page not fetched yet; false when every line is here.
    @discardableResult
    public func fetchAll() -> Bool {
        let start: UInt64? = lock.withLock {
            let r = replicaStore
            var l = r.scrollbackBase
            while l < r.firstLiveLine, r.history[l] != nil { l += 1 }
            if l >= r.firstLiveLine || historyExhausted == l || historyPending { return nil }
            historyPending = true
            return l
        }
        if let start { send(.fetchHistory(start: start, count: C2.maxHistoryRows)) }
        return start != nil
    }

    public func setFocus(_ focused: Bool) {
        let send: Bool = lock.withLock {
            wantFocus = focused
            if let s = focusSent, s != focused {
                focusSent = focused
                return true
            }
            return false
        }
        if send { self.send(.focus(focused)) }
    }

    public func close() {
        let s: UnixSocket? = lock.withLock {
            closed = true
            defer { socket = nil }
            return socket
        }
        s?.shutdownAndClose()
    }

    private func wake() {
        let fire: Bool = lock.withLock {
            if dirty { return false }
            dirty = true
            return true
        }
        if fire, let w = onWake { DispatchQueue.main.async(execute: w) }
    }

    private func run() {
        var backoff = 0.1
        while !lock.withLock({ closed }) {
            switch attachOnce() {
            case .attached: backoff = 0.1
            case .stop: return
            case .failed: break
            }
            if lock.withLock({ closed }) { return }
            Thread.sleep(forTimeInterval: backoff)
            backoff = min(backoff * 2, 2)
        }
    }

    private enum Outcome { case attached, stop, failed }

    private func attachOnce() -> Outcome {
        let sock: UnixSocket
        do {
            sock = try UnixSocket(path: socketPath)
        } catch {
            Log.info("pane \(paneId): C2 connect: \(error)")
            return .failed
        }
        let g: Geometry? = lock.withLock {
            if closed { return nil }
            socket = sock
            focusSent = nil
            return grid
        }
        guard let g else {
            sock.shutdownAndClose()
            return .stop
        }
        send(.attach(paneId: paneId, geometry: g))
        var attached = false
        while true {
            let frame: Frame
            do {
                let header = [UInt8](try sock.readExactly(5))
                let len = Int(header[0]) | Int(header[1]) << 8 | Int(header[2]) << 16 | Int(header[3]) << 24
                if len > C2.maxFrameLen { throw C2Error.tooLong(len) }
                frame = try Frame.decode(kind: header[4], payload: try sock.readExactly(len))
            } catch {
                Log.info("pane \(paneId): C2 read ended: \(error)")
                return attached ? .attached : .failed
            }
            var seq: UInt64?
            var focusToSend: Bool?
            do {
                switch frame {
                case .snapshot(let s):
                    seq = s.seq
                    try lock.withLock {
                        replicaStore.reset()
                        try replicaStore.apply(snapshot: s)
                        historyExhausted = nil
                        if focusSent == nil {
                            focusSent = wantFocus
                            focusToSend = wantFocus
                        }
                    }
                    attached = true
                case .delta(let d):
                    seq = d.seq
                    try lock.withLock { try replicaStore.apply(delta: d) }
                case .history(let h):
                    try lock.withLock {
                        try replicaStore.apply(history: h)
                        if h.lines.isEmpty { historyExhausted = h.start }
                        historyPending = false
                    }
                case .title(let t): lock.withLock { titleStore = t }
                case .exit(let code): lock.withLock { exitStore = code }
                case .attachRefused(_, let message):
                    Log.warn("pane \(paneId): attach refused: \(message)")
                    sock.shutdownAndClose()
                    return .stop
                default: break
                }
            } catch {
                Log.warn("pane \(paneId): bad frame, re-attaching: \(error)")
                sock.shutdownAndClose()
                return attached ? .attached : .failed
            }
            if let f = focusToSend { send(.focus(f)) }
            if let seq { send(.ack(seq)) }
            wake()
        }
    }
}
