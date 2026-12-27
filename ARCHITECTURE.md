# Architecture

ply is three processes and three pieces of wire:

| Piece | Where | Talks to |
|---|---|---|
| the app | `macos/` (Swift: AppKit and SwiftUI), binary `ply` | plyd over C1 (`run/plyd.sock`) and C2 (`run/data.sock`); nothing else |
| `plyd`, the daemon | `crates/daemon` (Rust, tokio) over `crates/term`, `crates/agents`, `crates/proto` | the app over C1 and C2; every pane's child process over its pty; `ply-hook` over C3 (`run/hook.sock`); Codex rollout files, Claude Code's usage cache and, for a prompt's images, its transcripts on disk, read-only |
| `ply-hook` | `crates/hook` (std + serde_json) | plyd over C3, once per hook or notify invocation |
| the agents | the user's own `claude` and `codex`, found on the login-shell `PATH` | their pty; `ply-hook` through the hooks and notify program ply passes per invocation |

The app is a **view**. It opens no pty, spawns no agent, reads no transcript and
emulates no terminal. plyd is a per-user LaunchAgent, not a child of the app, so
quitting, closing or crashing the app stops nothing: every pty and every agent
keeps running, and reopening the app shows each pane's current screen because
every attach is answered with a Snapshot. plyd has no idle exit; only closing a
pane or `daemon.shutdown {kill_panes:true}` stops a process, and a rebuilt plyd
replaces the running one only once that one stops (`docs/development.md`,
**Replacing a running plyd**).

ply makes no network request (INV-1). It never calls a model, holds a key,
rewrites a prompt or picks a model; everything it knows about a session comes
from the CLI's own hooks, notify payloads, OSC 9 notifications and Codex's
rollout files (a Claude Code transcript is opened only for the images of its prompts), and the plan usage `usage.get` answers is what the CLIs last
reported: Claude Code's status line payload in any Claude pane, else what the
CLIs recorded on disk; no app shows it today. Switching the Claude account runs Claude
Code's own `claude auth login` in a pane and restarts the Claude panes on the
new sign-in; ply keeps only the accounts' emails and organizations. Codex's
sign-in runs its own `codex login` the same way and restarts the Codex panes;
ply reads Codex's `auth.json` only for the email, plan and whether it is an API
key, and keeps no token or key.

## Three boundaries

**C1, control: app ⇄ plyd.** JSON lines over `run/plyd.sock`, at most 1 MiB a
line, `#[serde(deny_unknown_fields)]` on every struct, `PROTOCOL_VERSION = 1`
checked at `hello`. Requests carry an id and a method (`workspace.*`, `pane.*`,
`session.list`, `theme.set`, `layout.*`, `settings.*`, `daemon.shutdown`,
`usage.get`, the Claude account switch's `account.*` and Codex's sign-in,
`codex.*`); plyd broadcasts events (`pane.added`, `pane.removed`,
`pane.status`, `pane.progress`, `pane.meta`, `pane.exit`, `daemon.stopping`,
`account.changed`, `codex.changed`) to every client. The task queue and
`skill.list` were removed with the React app.
The Rust types in `crates/proto/src/control.rs` and `pane.rs` are the single
source; plyd and the app both use them. C1 carries no pty bytes (INV-2).
`docs/control-channel.md` is the whole protocol.

**C2, screen data: plyd ⇄ each visible pane.** Binary frames over
`run/data.sock`, one connection per attached pane, `len:u32 LE · kind:u8 ·
payload`, at most 1 MiB, encoded by hand in `crates/proto/src/data.rs`; golden
frames in `crates/proto/tests/golden/c2/` pin every byte, and ATTACH carries
`C2_VERSION` (2), which plyd checks first. The client sends ATTACH, RESIZE, KEY, MOUSE, PASTE,
FOCUS, FETCH_HISTORY and ACK; plyd sends SNAPSHOT, DELTA (changed rows only),
HISTORY, TITLE, BELL, EXIT, PASTE_REJECTED, ATTACH_REFUSED and CLIPBOARD_WRITE
(OSC 52; the app does not act on BELL, PASTE_REJECTED or CLIPBOARD_WRITE yet). Scrollback is addressed by
absolute line from each frame's `scrollback_base`. Colours stay
symbolic and are resolved against the app's theme. Flow control: at most 4
unacked Deltas, at most 120 Hz, a forced Snapshot after 3 s blocked, a
disconnect after 30 s without an Ack. `docs/screen-protocol.md` has every byte.

**C3, hook ingress: `ply-hook` → plyd.** One JSON line over `run/hook.sock`:
`{v, pane_id, cli, event, payload}` with the CLI's raw JSON inside. `ply-hook`
reads `PLY_PANE_ID` and `PLY_HOOK_SOCK` from the environment the pane was
launched with, gives up after 200 ms, never prints to stdout and exits 0 on
every path, so it can neither block nor decide for the CLI (INV-12, INV-14).
Codex also reports through OSC 9 in its pty stream (read through libghostty-vt's
notification callback) and through its rollout JSONL files (tailed by offset).
`docs/agents.md` covers every signal and the status state machine.

## The module map

```
crates/proto/src
├── lib.rs           the three protocols and their versions
├── control.rs       C1: ClientMsg, ServerMsg, every request and event, ErrorCode, MAX_LINE_BYTES
├── pane.rs          Pane, PaneStatus, Progress, Workspace, Tab, Layout, Session, TerminalTheme, Settings,
│                    Usage (the CLIs' plan usage), the Claude and Codex accounts
├── data.rs          C2: Frame, the hand-written little-endian codec, FrameReader, cells, styles, input payloads
├── hook.rs          C3: HookEnvelope
└── version.rs       PROTOCOL_VERSION, C2_VERSION, HOOK_VERSION and the one comparison

crates/ghostty-sys   build.rs + fetch.rs (verified ghostty 0fa3d57 and package downloads, zig build into OUT_DIR) · lib.rs (the only FFI)

crates/term/src      (feature `engine` = plyd only)
├── engine.rs        Engine: one pane's libghostty-vt terminal behind a safe API; palette replies, idle compression
├── engine/          cells.rs (cells and styles → C2) · effects.rs (the C callbacks) · encoders.rs · render.rs
├── delta.rs         per-client Snapshot / Delta / History building
├── input.rs         KEY, MOUSE, PASTE, FOCUS encoded against the pane's live modes
├── replica.rs       the C2 decoder the app draws from (also the tests' and the command-line client's), always compiled
└── palette.rs       16 ANSI colours, fg/bg/cursor/selection, the 256-colour cube

crates/agents/src
├── adapter.rs       Adapter and AgentSession: launch specs and signals, the contract plyd drives
├── claude/          mod.rs (launch, hook payloads → signals) · settings.rs (the hooks-only --settings file) ·
│                    progress.rs (TodoWrite and Task tools) · usage.rs (status line rate limits, the .claude.json cache) ·
│                    account.rs (`claude auth status` and `claude auth login` argv, the status parser) ·
│                    background.rs (`claude agents` argv, the background session of a session id) ·
│                    transcript.rs (the images of a transcript's prompts)
├── codex/           mod.rs (launch, -c overrides, thread binding) · notify.rs · osc9.rs (classification) ·
│                    rollout.rs (records, update_plan, discovery, the images of prompts) · literal.rs (code-mode JS literals) ·
│                    usage.rs (token_count rate limits) · account.rs (`codex login` argv, the auth.json and ID token parser)
├── install.rs       reads a CLI's version from its install layout without executing it
├── usage.rs         what both usage parsers share: window labels, RFC 3339 times
├── image.rs         an `[Image #N]` label and the image behind it · base64.rs
├── meta.rs · plan.rs · version.rs

crates/hook/src      main.rs: stdin (or Codex's last argv) → one C3 line, 200 ms, exit 0

crates/daemon/src
├── main.rs          plyd's command line (--foreground, install-agent, …)
├── daemon.rs        the lifetime: open the store, restore panes, serve C1, C2 and C3, stop only when asked
├── server/          control.rs (C1) · data.rs (C2) · hooks.rs (C3) · mod.rs
├── panes/           registry.rs (workspaces, tabs, panes, mirrored to SQLite) · pane.rs (one task per pane:
│                    the only owner of its Engine, pty channels and attached clients) · agent.rs (one agent
│                    process's session, status machine, progress limit and tailer) · state.rs (the spec 6.3
│                    machine) · rest.rs (when a process can stop for a reload without losing anything) ·
│                    launch.rs (create, resume, restore, the move onto a CLI's update) · mod.rs
├── tail.rs          C4: finding and tailing a Codex pane's rollout
├── usage.rs         usage.get: Claude panes' status line reports, else the CLIs' own files, bounded, cached 5 s
├── images.rs        pane.image: a prompt's image out of the CLI's session file, into the pane's directory
├── claude.rs        runs Claude Code's own JSON commands (`claude auth status`, `claude agents`), bounded
├── accounts.rs      account.list / account.switch: `claude auth status`, the sign-in pane, the restart on a new sign-in;
│                    accounts/codex.rs: codex.account / codex.sign_in, auth.json read-only, `codex login`, the same restart
├── osc.rs · branch.rs   OSC 7/9 and typed input; the git branch label
├── publisher.rs     the C2 delivery rules as small clocked state machines
├── pty.rs           rustix pty + Command, setsid/TIOCSCTTY in the one audited pre_exec block
├── login.rs         the login shell and the environment every pane starts with
├── db/              mod.rs · migrations/ (schema v3: v1's tables; v2 added `tasks`, v3 drops it)
├── config.rs · paths.rs · lock.rs (one plyd per data directory)
├── launchd.rs       the LaunchAgent plyd installs for itself (`plyd install-agent`)
└── power.rs         prevent idle sleep while a pane is running (caffeinate -i -w)

macos/               (Swift package `Ply`, binary `ply`; `swift test` runs its tests)
├── Sources/PlyKit   the protocol side, no UI: C1.swift and C2.swift (the wire types, golden-tested against
│                    crates/proto/tests/golden), Control.swift (one-shot requests, the event stream, the app log),
│                    DataConnection.swift (C2 per pane on its own thread: attach, ack, history, re-attach
│                    100 ms → 2 s), Replica.swift (the screen from Snapshots, Deltas and History), Selection.swift
│                    (copy text, words, find, links), Directories.swift (the new-pane folder suggestions),
│                    Folders.swift (the bar's folders, addresses, pane frames and what a cell says),
│                    Question.swift (a permission dialog read off a screen), Round.swift (the order ⌘J goes in),
│                    Mark.swift (where the user stopped reading), Overview.swift (the overview's frames),
│                    Drops.swift (dropped files and pasted images), Pictures.swift (which rows name a prompt's
│                    images, the room and the sizes they get, loading them), Palette.swift (the theme for the accent),
│                    Launcher.swift (finding and starting plyd), Socket.swift, Models.swift
├── Sources/PlyUI    AppKit and SwiftUI: App.swift (the window, the menu bar and every ⌘ chord), AppModel.swift
│                    (tabs, focus, layout.save, events), TerminalView.swift (CoreText drawing, keys and IME, mouse,
│                    selection, scrollback, drops), ZoomView.swift (a prompt's image grown), PaneController.swift (one pane: its connection, view and find),
│                    TopBar.swift (folders, pane cells, the waiting pill, the account button),
│                    Views.swift (the pane grid and its slides, headers, find bar),
│                    Waiting.swift (⌘J, the answer card's question, panes read off screen), Closing.swift
│                    (close and undo), NewPane.swift (the new-pane form), Panels.swift (the card, the overview,
│                    the strips beside a grown pane), AccountMenu.swift, KeyField.swift, Keys.swift, Theme.swift
└── Sources/Ply      main.swift
```

## The terminal, end to end

plyd reads each pty on a dedicated std thread into a bounded channel; the pane's
task writes the bytes into its libghostty-vt `Engine`, which answers colour and
device queries itself (OSC 4/10/11, DA, DSR, `CSI ?u`, XTVERSION `ply <version>`)
from the palette the app sent with `theme.set` — set before any child starts,
because Codex probes within 250 ms. Dirty rows become a per-client Delta; while
DEC 2026 synchronized output is open no Delta is built (150 ms cap); an idle pane
sends nothing and is compressed after it goes quiet.

In the app, only the active tab's panes have a view (and for 0.29 s those of the
tab just left, while they slide away), which the grid lays out as equal columns
up to three and quadrants at four (while the tab is zoomed the focused one is grown
and the others are strips); plyd caps a tab at four panes (`tab_full`). Each view's connection (`DataConnection.swift`) reads and decodes C2 on a thread of
its own into a `Replica` and wakes the view once per batch of frames; the view
redraws once per wake, and an idle pane costs nothing. The terminal view
(`TerminalView.swift`) draws each row as background rectangles and one CoreText
line with every glyph moved to its cell, shaping a row again only when its
content changed. Keys, mouse,
paste and focus go back as C2 events and plyd encodes them against the pane's
live modes; the app never mirrors terminal modes. `docs/terminal.md` has the details and the
measured numbers.

## Startup

The app (`just app` then `macos/.build/debug/ply`, or the bundle's `MacOS/ply`) resolves its data
directory (`PLY_HOME`, else `~/Library/Application Support/ply`) and, before it
opens the window, connects to `run/plyd.sock`. If nothing answers,
`Launcher.swift` starts plyd and waits up to 10 s for it: with `PLY_HOME` set it
runs `plyd --foreground` against that directory, detached; without it, it calls
`plyd install-agent`, which writes `~/Library/LaunchAgents/dev.ply.app.plyd.plist`
and kickstarts it. It finds plyd as `$PLY_PLYD`, else beside its own executable
(the bundle's `Contents/MacOS/plyd`, so the LaunchAgent names the bundle's
plyd), else the checkout's `target/release/plyd`, else `target/debug/plyd`. plyd takes the single-instance lock, opens `ply.db`, restores
tabs and panes (a pane whose process is gone becomes `lost` and can be resumed
with the CLI's own resume), binds its sockets under `run/` (mode 0700), reopens
the lost panes that have no session to resume afresh and, with
`resume_sessions_on_start` (the default), resumes the others, and serves until
`daemon.shutdown`. The app then registers its bundled Geist Mono, opens the
window and loads over C1 (taking the text size from the first load):
`settings.get`, `theme.set` with the palette for the stored accent,
`workspace.list` (the home directory's workspace, else the most recently
opened), `layout.get` and `pane.list`; an event stream on a connection of its
own (`client` `ply-app`) keeps it current and loads again after a reconnect.

## Layering rules

- The app is native Swift, AppKit and SwiftUI, in `macos/` (the owner's call
  on 2026-12-04, after the GPUI app of 2026-11-11). It is not a cargo crate and
  links no ply crate: it speaks C1 and C2 itself, held to the golden files.
  The GPUI app it replaced was deleted the same day; plyd, ply-term and
  ply-agents never link `gpui` (`checkCrateLayers`).
- libghostty-vt is linked only by plyd: `ghostty-sys` is reached through
  ply-term's `engine` feature, and only ply-daemon enables it
  (`checkInv17Ghostty`, which also checks that `ghostty-sys/build.rs` pins
  the ghostty commit, an archive URL naming it and the archive's SHA-256).
- Each crate's dependencies are checked against the table in `CLAUDE.md`
  (`checkCrateLayers`): every crate has an allow-list, so a new dependency
  needs a row change (dev- and build-dependencies may go beyond it), and
  ply-agents does no I/O beyond reading the files it is given.
- ply never creates, removes or records git worktrees; the only worktree column
  is `worktree_seen`, what the CLI reported (`checkInv7Worktrees`).
- Every direct dependency is admitted in `deps.allow.toml` with its INV-16
  numbers (`scripts/check-deps.ts`); `cargo deny` bans HTTP clients for every
  ply crate.
