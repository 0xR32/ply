import Foundation

public typealias PaneID = UInt64

public let maxPanesPerTab = 4

public enum Cli: String, Codable, Sendable, CaseIterable {
    case claude, codex, shell
}

public enum PaneStatus: String, Codable, Sendable {
    case starting, idle, running
    case waitingPermission = "waiting_permission"
    case waitingInput = "waiting_input"
    case exited, lost
}

public struct Progress: Codable, Equatable, Sendable {
    public var done: UInt32
    public var total: UInt32
    public var current: String?
}

public struct Pane: Codable, Equatable, Sendable, Identifiable {
    public var id: PaneID
    public var workspaceId: UInt64
    public var tabId: UInt64
    public var position: UInt32
    public var cli: Cli
    public var cwd: String
    public var title: String
    public var status: PaneStatus
    public var detail: String?
    public var progress: Progress?
    public var modelSeen: String?
    public var worktreeSeen: String?
    public var branch: String?
    public var project: String?
    public var gitWorktree: String?
    public var sessionRef: String?
    public var exitCode: Int32?
    public var createdAt: UInt64
    public var closedAt: UInt64?
    public var lastActivityAt: UInt64?

    enum CodingKeys: String, CodingKey {
        case id, cli, cwd, title, status, detail, progress, branch, project, position
        case workspaceId = "workspace_id", tabId = "tab_id", modelSeen = "model_seen"
        case worktreeSeen = "worktree_seen", gitWorktree = "git_worktree", sessionRef = "session_ref"
        case exitCode = "exit_code", createdAt = "created_at", closedAt = "closed_at"
        case lastActivityAt = "last_activity_at"
    }

    public var needsYou: Bool { status == .waitingPermission || status == .waitingInput }

    public var planDone: Bool {
        guard status == .idle, let p = progress else { return false }
        return p.total > 0 && p.done >= p.total
    }
}

public struct Workspace: Codable, Equatable, Sendable {
    public var id: UInt64
    public var path: String
    public var name: String
    public var openedAt: UInt64

    enum CodingKeys: String, CodingKey {
        case id, path, name
        case openedAt = "opened_at"
    }
}

public struct Tab: Codable, Equatable, Sendable {
    public var id: UInt64
    public var name: String
    public var position: UInt32
    public var paneIds: [PaneID]
    public var focusPaneId: PaneID?
    public var zoomed: Bool

    public init(id: UInt64, name: String, position: UInt32, paneIds: [PaneID], focusPaneId: PaneID?, zoomed: Bool) {
        self.id = id
        self.name = name
        self.position = position
        self.paneIds = paneIds
        self.focusPaneId = focusPaneId
        self.zoomed = zoomed
    }

    enum CodingKeys: String, CodingKey {
        case id, name, position, zoomed
        case paneIds = "pane_ids", focusPaneId = "focus_pane_id"
    }
}

public struct Layout: Codable, Equatable, Sendable {
    public var tabs: [Tab]
    public var activeTabId: UInt64?

    public init(tabs: [Tab], activeTabId: UInt64?) {
        self.tabs = tabs
        self.activeTabId = activeTabId
    }

    enum CodingKeys: String, CodingKey {
        case tabs
        case activeTabId = "active_tab_id"
    }
}

public struct Session: Codable, Equatable, Sendable {
    public var paneId: PaneID
    public var workspaceId: UInt64
    public var cli: Cli
    public var cwd: String
    public var title: String
    public var status: PaneStatus
    public var sessionRef: String?
    public var modelSeen: String?
    public var worktreeSeen: String?
    public var exitCode: Int32?
    public var createdAt: UInt64
    public var closedAt: UInt64?
    public var lastActivityAt: UInt64?

    enum CodingKeys: String, CodingKey {
        case cli, cwd, title, status
        case paneId = "pane_id", workspaceId = "workspace_id", sessionRef = "session_ref"
        case modelSeen = "model_seen", worktreeSeen = "worktree_seen", exitCode = "exit_code"
        case createdAt = "created_at", closedAt = "closed_at", lastActivityAt = "last_activity_at"
    }
}

public struct Rgb: Equatable, Hashable, Sendable, Codable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.init(UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF))
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard s.count == 7, s.first == "#", let v = UInt32(s.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "expected #RRGGBB, got \(s)"))
        }
        self.init(hex: v)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(String(format: "#%02X%02X%02X", r, g, b))
    }
}

public struct TerminalTheme: Codable, Equatable, Sendable {
    public var ansi: [Rgb]
    public var fg: Rgb
    public var bg: Rgb
    public var cursor: Rgb
    public var cursorText: Rgb
    public var selectionBg: Rgb
    public var selectionFg: Rgb
}

public enum AccentName: String, Codable, Sendable, CaseIterable {
    case blue, mint, violet, sand
}

public enum OptionAsMeta: String, Codable, Sendable {
    case off, left, right, both
}

public struct Settings: Codable, Equatable, Sendable {
    public var accent: AccentName = .blue
    public var optionAsMeta: OptionAsMeta = .off
    public var keepAwakeWhileRunning = true
    public var resumeSessionsOnStart = true
    public var usePlyColoursInClaude = true
    public var codexPlanTool = true
    public var scrollbackLines: UInt32 = 10_000
    public var fontSize: Float = 12.5

    public init() {}

    enum CodingKeys: String, CodingKey {
        case accent
        case optionAsMeta = "option_as_meta", keepAwakeWhileRunning = "keep_awake_while_running"
        case resumeSessionsOnStart = "resume_sessions_on_start", usePlyColoursInClaude = "use_ply_colours_in_claude"
        case codexPlanTool = "codex_plan_tool", scrollbackLines = "scrollback_lines", fontSize = "font_size"
    }
}

public struct UsageWindow: Codable, Equatable, Sendable {
    public var label: String
    public var windowMinutes: UInt32?
    public var usedPercent: Double
    public var resetsAt: UInt64?
    public var models: [String]

    enum CodingKeys: String, CodingKey {
        case label, models
        case windowMinutes = "window_minutes", usedPercent = "used_percent", resetsAt = "resets_at"
    }
}

public struct CliUsage: Codable, Equatable, Sendable {
    public var asOf: UInt64
    public var plan: String?
    public var windows: [UsageWindow]

    enum CodingKeys: String, CodingKey {
        case plan, windows
        case asOf = "as_of"
    }
}

public struct Usage: Codable, Equatable, Sendable {
    public var claude: CliUsage?
    public var codex: CliUsage?
}

public struct ClaudeAccount: Codable, Equatable, Hashable, Sendable {
    public var email: String
    public var orgId: String?
    public var orgName: String?
    public var plan: String?

    enum CodingKeys: String, CodingKey {
        case email, plan
        case orgId = "org_id", orgName = "org_name"
    }

    public func sameAccount(_ other: ClaudeAccount) -> Bool {
        email.caseInsensitiveCompare(other.email) == .orderedSame && orgId == other.orgId
    }
}

public struct ClaudeAccounts: Codable, Equatable, Sendable {
    public var current: ClaudeAccount?
    public var known: [ClaudeAccount]
    public var signingIn: PaneID?

    public init(current: ClaudeAccount? = nil, known: [ClaudeAccount] = [], signingIn: PaneID? = nil) {
        self.current = current
        self.known = known
        self.signingIn = signingIn
    }

    enum CodingKeys: String, CodingKey {
        case current, known
        case signingIn = "signing_in"
    }
}

public struct CodexAccount: Codable, Equatable, Sendable {
    public var email: String?
    public var plan: String?
    public var apiKey: Bool

    enum CodingKeys: String, CodingKey {
        case email, plan
        case apiKey = "api_key"
    }
}

/// What `pane.image` answers: the file of a prompt's image.
public struct ImageFile: Codable, Equatable, Sendable {
    public var path: String
}

/// What `pane.update` answers: the agent panes behind their CLI's installed version.
public struct Updating: Codable, Equatable, Sendable {
    /// Those that restart at once, and those that do once they are at rest.
    public var restarting: UInt32
    public var waiting: UInt32

    public init(restarting: UInt32, waiting: UInt32) {
        self.restarting = restarting
        self.waiting = waiting
    }

    public var summary: String {
        func panes(_ n: UInt32) -> String { n == 1 ? "1 pane" : "\(n) panes" }
        switch (restarting, waiting) {
        case (0, 0): return "Claude and Codex are up to date in every pane"
        case (_, 0): return "Updating \(panes(restarting))"
        case (0, _): return "\(panes(waiting)) will update once idle with no unsent text"
        default: return "Updating \(panes(restarting)) · \(waiting) more once idle with no unsent text"
        }
    }
}

public struct CodexAccounts: Codable, Equatable, Sendable {
    public var current: CodexAccount?
    public var signingIn: PaneID?

    public init(current: CodexAccount? = nil, signingIn: PaneID? = nil) {
        self.current = current
        self.signingIn = signingIn
    }

    enum CodingKeys: String, CodingKey {
        case current
        case signingIn = "signing_in"
    }
}

public enum SignInOutcome: String, Codable, Sendable {
    case signedIn = "signed_in"
    case otherAccount = "other_account"
    case unchanged, failed, cancelled
}
