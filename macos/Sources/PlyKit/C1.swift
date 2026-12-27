import Foundation

public enum C1 {
    public static let protocolVersion: UInt16 = 1
    public static let maxLineBytes = 1 << 20
}

public enum ErrorCode: String, Codable, Sendable {
    case cliNotFound = "cli_not_found"
    case cliTooOld = "cli_too_old"
    case badRequest = "bad_request"
    case unknownMethod = "unknown_method"
    case versionMismatch = "version_mismatch"
    case notFound = "not_found"
    case paneAlive = "pane_alive"
    case invalidState = "invalid_state"
    case spawnFailed = "spawn_failed"
    case shuttingDown = "shutting_down"
    case tabFull = "tab_full"
    case `internal`
}

public struct ErrorBody: Codable, Equatable, Sendable, Error {
    public var code: ErrorCode
    public var msg: String
}

public indirect enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let u = try? c.decode(UInt64.self) { self = .uint(u) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .uint(let u): try c.encode(u)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }
}

public struct Empty: Codable, Equatable, Sendable {
    public init() {}
}

public struct WorktreeOption: Codable, Equatable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
}

public enum Answer: String, Codable, Sendable { case yes, no }

/// One C1 method call: its wire name and params.
public enum Call: Sendable {
    case workspaceList
    case workspaceOpen(path: String)
    case paneList(workspaceId: UInt64)
    case paneCreate(workspaceId: UInt64, tabId: UInt64?, cli: Cli, cwd: String, worktree: WorktreeOption?, prompt: String?)
    case paneClose(paneId: PaneID, kill: Bool)
    case paneAnswer(paneId: PaneID, answer: Answer)
    case paneResume(paneId: PaneID)
    case paneUpdate
    case paneImage(paneId: PaneID, number: UInt32, prompt: String?)
    case sessionList(workspaceId: UInt64, includeClosed: Bool)
    case themeSet(TerminalTheme)
    case layoutGet(workspaceId: UInt64)
    case layoutSave(workspaceId: UInt64, layout: Layout)
    case settingsGet
    case settingsSet(Settings)
    case daemonShutdown(killPanes: Bool)
    case usageGet
    case accountList
    case accountSwitch(workspaceId: UInt64, account: ClaudeAccount?)
    case codexAccount
    case codexSignIn(workspaceId: UInt64)

    public var method: String {
        switch self {
        case .workspaceList: "workspace.list"
        case .workspaceOpen: "workspace.open"
        case .paneList: "pane.list"
        case .paneCreate: "pane.create"
        case .paneClose: "pane.close"
        case .paneAnswer: "pane.answer"
        case .paneResume: "pane.resume"
        case .paneUpdate: "pane.update"
        case .paneImage: "pane.image"
        case .sessionList: "session.list"
        case .themeSet: "theme.set"
        case .layoutGet: "layout.get"
        case .layoutSave: "layout.save"
        case .settingsGet: "settings.get"
        case .settingsSet: "settings.set"
        case .daemonShutdown: "daemon.shutdown"
        case .usageGet: "usage.get"
        case .accountList: "account.list"
        case .accountSwitch: "account.switch"
        case .codexAccount: "codex.account"
        case .codexSignIn: "codex.sign_in"
        }
    }

    public var params: JSONValue {
        func enc<T: Encodable>(_ v: T) -> JSONValue {
            (try? JSONValue.decodeFrom(JSONEncoder().encode(v))) ?? .object([:])
        }
        func u(_ v: UInt64) -> JSONValue { .uint(v) }
        switch self {
        case .workspaceList, .paneUpdate, .settingsGet, .usageGet, .accountList, .codexAccount:
            return .object([:])
        case .workspaceOpen(let path):
            return .object(["path": .string(path)])
        case .paneList(let w), .layoutGet(let w), .codexSignIn(let w):
            return .object(["workspace_id": u(w)])
        case let .paneCreate(w, tab, cli, cwd, worktree, prompt):
            var o: [String: JSONValue] = ["workspace_id": u(w), "cli": .string(cli.rawValue), "cwd": .string(cwd)]
            if let tab { o["tab_id"] = u(tab) }
            if let worktree { o["worktree"] = .object(["name": .string(worktree.name)]) }
            if let prompt { o["prompt"] = .string(prompt) }
            return .object(o)
        case let .paneClose(p, kill):
            return .object(["pane_id": u(p), "kill": .bool(kill)])
        case let .paneAnswer(p, answer):
            return .object(["pane_id": u(p), "answer": .string(answer.rawValue)])
        case .paneResume(let p):
            return .object(["pane_id": u(p)])
        case let .paneImage(p, number, prompt):
            var o: [String: JSONValue] = ["pane_id": u(p), "number": u(UInt64(number))]
            if let prompt { o["prompt"] = .string(prompt) }
            return .object(o)
        case let .sessionList(w, closed):
            return .object(["workspace_id": u(w), "include_closed": .bool(closed)])
        case .themeSet(let theme):
            return .object(["palette": enc(theme)])
        case let .layoutSave(w, layout):
            return .object(["workspace_id": u(w), "layout": enc(layout)])
        case .settingsSet(let s):
            return .object(["settings": enc(s)])
        case .daemonShutdown(let kill):
            return .object(["kill_panes": .bool(kill)])
        case let .accountSwitch(w, account):
            var o: [String: JSONValue] = ["workspace_id": u(w)]
            if let account { o["account"] = enc(account) }
            return .object(o)
        }
    }
}

extension JSONValue {
    static func decodeFrom(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

public enum ServerMsg: Equatable, Sendable {
    case welcome(v: UInt16, daemonVersion: String)
    case res(id: UInt64, result: Result<JSONValue, ErrorBody>)
    case evt(Event)
}

public struct PaneStatusEvent: Codable, Equatable, Sendable {
    public var paneId: PaneID
    public var status: PaneStatus
    public var detail: String?
    public var exitCode: Int32?
    public var at: UInt64

    enum CodingKeys: String, CodingKey {
        case status, detail, at
        case paneId = "pane_id", exitCode = "exit_code"
    }
}

public struct PaneMetaEvent: Codable, Equatable, Sendable {
    public var paneId: PaneID
    public var model: String?
    public var worktree: String?
    public var cwd: String
    public var branch: String?
    public var project: String?
    public var gitWorktree: String?

    enum CodingKeys: String, CodingKey {
        case model, worktree, cwd, branch, project
        case paneId = "pane_id", gitWorktree = "git_worktree"
    }
}

public struct AccountChangedEvent: Codable, Equatable, Sendable {
    public var paneId: PaneID
    public var outcome: SignInOutcome
    public var panes: UInt32

    enum CodingKeys: String, CodingKey {
        case outcome, panes
        case paneId = "pane_id"
    }
}

public enum Event: Equatable, Sendable {
    case paneAdded(Pane)
    case paneRemoved(PaneID)
    case paneStatus(PaneStatusEvent)
    case paneProgress(PaneID, Progress?)
    case paneMeta(PaneMetaEvent)
    case paneExit(PaneID, code: Int32)
    case daemonStopping
    case accountChanged(AccountChangedEvent, account: ClaudeAccount?)
    case codexChanged(AccountChangedEvent, account: CodexAccount?)
    case unknown(String)
}

public enum C1Error: Error, Equatable, CustomStringConvertible {
    case lineTooLong(Int)
    case malformed(String)

    public var description: String {
        switch self {
        case .lineTooLong(let n): "a line of \(n) bytes passes the 1 MiB cap"
        case .malformed(let s): "unreadable C1 line: \(s)"
        }
    }
}

extension C1 {
    public static func helloLine(client: String, appVersion: String) -> Data {
        line(.object(["t": .string("hello"), "v": .uint(UInt64(protocolVersion)), "client": .string(client), "app_version": .string(appVersion)]))
    }

    public static func requestLine(id: UInt64, _ call: Call) -> Data {
        line(.object(["t": .string("req"), "id": .uint(id), "m": .string(call.method), "p": call.params]))
    }

    static func line(_ v: JSONValue) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var d = (try? e.encode(v)) ?? Data()
        d.append(0x0A)
        return d
    }

    public static func decodeServer(_ line: Data) throws -> ServerMsg {
        if line.count > maxLineBytes { throw C1Error.lineTooLong(line.count) }
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: line), case .string(let t)? = o["t"] else {
            throw C1Error.malformed("no \"t\" tag")
        }
        switch t {
        case "welcome":
            guard case .uint(let v)? = o["v"], case .string(let dv)? = o["daemon_version"] else { throw C1Error.malformed("welcome") }
            return .welcome(v: UInt16(truncatingIfNeeded: v), daemonVersion: dv)
        case "res":
            guard case .uint(let id)? = o["id"], case .bool(let ok)? = o["ok"] else { throw C1Error.malformed("res") }
            if ok { return .res(id: id, result: .success(o["r"] ?? .object([:]))) }
            guard let err = o["err"] else { throw C1Error.malformed("res without err") }
            return .res(id: id, result: .failure(try err.decode(ErrorBody.self)))
        case "evt":
            guard case .string(let e)? = o["e"] else { throw C1Error.malformed("evt") }
            return .evt(try decodeEvent(e, o["p"] ?? .object([:])))
        default:
            throw C1Error.malformed("tag \(t)")
        }
    }

    static func decodeEvent(_ name: String, _ p: JSONValue) throws -> Event {
        guard case .object(let o) = p else { throw C1Error.malformed("event payload") }
        func pane() throws -> PaneID {
            guard case .uint(let id)? = o["pane_id"] else { throw C1Error.malformed("\(name) without pane_id") }
            return id
        }
        switch name {
        case "pane.added": return .paneAdded(try p.decode(Pane.self))
        case "pane.removed": return .paneRemoved(try pane())
        case "pane.status": return .paneStatus(try p.decode(PaneStatusEvent.self))
        case "pane.progress": return .paneProgress(try pane(), try o["progress"].map { try $0.decode(Progress.self) })
        case "pane.meta": return .paneMeta(try p.decode(PaneMetaEvent.self))
        case "pane.exit":
            let code: Int32
            switch o["code"] {
            case .int(let i)?: code = Int32(truncatingIfNeeded: i)
            case .uint(let u)?: code = Int32(truncatingIfNeeded: u)
            default: throw C1Error.malformed("pane.exit without code")
            }
            return .paneExit(try pane(), code: code)
        case "daemon.stopping": return .daemonStopping
        case "account.changed":
            let account = try o["account"].map { try $0.decode(ClaudeAccount.self) }
            return .accountChanged(try p.decode(AccountChangedEvent.self), account: account)
        case "codex.changed":
            let account = try o["account"].map { try $0.decode(CodexAccount.self) }
            return .codexChanged(try p.decode(AccountChangedEvent.self), account: account)
        default: return .unknown(name)
        }
    }
}
