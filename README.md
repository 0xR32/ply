# ply

ply is a macOS app that runs the real `claude` (Claude Code) and `codex` (Codex CLI) terminal UIs side by side, each
in its own terminal pane, and adds what a terminal multiplexer lacks: a status per pane (running, needs permission,
needs input, your turn, exited), progress from the agent's own plan, a stored history of every session, the CLIs' own
worktrees, and a keyboard-first layout: one item per folder in the bar, its panes on screens of up to four (side by
side up to three, quadrants at four). The agents keep running when the window closes.

ply is **not** an LLM wrapper. It makes no network requests, calls no model API, holds no keys, rewrites no prompts,
hands no transcripts between CLIs and never picks a model or effort level: those are changed inside the CLI session.
ply only manages terminal panes and tracks and stores sessions.

## How it works

Two processes cooperate over three local Unix-socket protocols:

- **Ply.app** is a native macOS app in Swift (`macos/`: AppKit and SwiftUI, the terminal drawn with CoreText). It
  draws the bar, panes, the new-pane form, the overview, the answer card, the account menu and the terminal view, and sends control requests. Each
  visible pane's screen rows are decoded on a thread of their own and a pane redraws only when its rows changed, so
  an idle window draws nothing. Text is selected with the mouse and copied with ⌘C, ⌘F finds in a pane's scrollback,
  ⌘-click opens a link, dropped files are typed as paths, ⌘V pastes text or an image (saved, then typed as a path the
  CLI reads), a prompt's images are shown under it and grow with a click, and clicks and drags reach programs that report the mouse. It never opens a pty, never spawns an agent
  and never sees raw pty bytes.
- **plyd** is a per-user LaunchAgent, not a child of the app. It owns every pane's process and pty, runs one
  [libghostty-vt](https://github.com/ghostty-org/ghostty) terminal per pane, encodes keys, mouse, focus and paste
  against that terminal's live modes, derives each pane's status from the CLIs' own hooks and notifications, and
  stores sessions in SQLite. Quitting or crashing the app stops nothing; reopening it shows every pane's current
  screen at once.

The protocols are **C1** control (JSON lines on `run/plyd.sock`: panes, tabs, sessions, status events), **C2** screen
data (binary frames on `run/data.sock`, one connection per visible pane: snapshots, deltas, history, input) and **C3**
hook ingress (`ply-hook`, which Claude Code hooks and Codex's notify program run, forwards one JSON line to
`run/hook.sock`). The wire types live in `crates/proto`; the Swift app speaks them itself, held to the same golden files.

## Repository layout

```
Cargo.toml, rust-toolchain.toml   Rust workspace (toolchain 1.97.1), exact dependency pins
package.json, bun.lock            Bun, Biome and TypeScript for scripts/ (exact pins)
crates/proto                      ply-proto: C1, C2, C3 wire types and protocol versions
crates/ghostty-sys                the Zig build of libghostty-vt and its C declarations (the only FFI crate)
crates/term                       ply-term: the libghostty-vt engine wrapper (plyd only) and the C2 replica
crates/agents                     ply-agents: Claude Code and Codex launch specs, hook and rollout parsing
crates/daemon                     ply-daemon, binary plyd
crates/hook                       ply-hook, the hook and notify forwarder
macos/                            the app, binary ply: the Swift package `just dmg` bundles; the icon and fonts in assets/ (SIL OFL)
scripts/                          repository gates (check-rules, check-deps, check-pr) and the bundle script (dmg)
deps.allow.toml                   every admitted dependency with its INV-16 numbers
docs/                             one document per subject (control channel, screen protocol, agents, terminal, …)
ARCHITECTURE.md                   processes, wire boundaries, module map, layering
CLAUDE.md                         rules for agents working in this repository
```

## Prerequisites

macOS 14 or later on Apple Silicon, with:

- Rust 1.97.1 (`rust-toolchain.toml` selects it; `rustup` installs it), plus `cargo-nextest` and `cargo-deny` for the
  full gate set
- Zig 0.17.0 on `PATH` or in `$ZIG` (libghostty-vt builds with it; the first build downloads the ghostty source, about
  40 MB, once)
- Xcode with Swift 6, selected with `xcode-select`, for the app in `macos/`
- Bun 1.3.10, for the gates and the bundle script in `scripts/`
- [just](https://github.com/casey/just)
- `claude` and/or `codex` installed and signed in, for real agent panes

## Commands

| Command | What it does |
|---|---|
| `bun install` | installs the scripts' tools: Biome, TypeScript, Bun's types (exact pins from `bun.lock`) |
| `cargo build --workspace` | builds every crate, including `plyd`, `ply-hook` and the app |
| `just app` | builds the Swift app; `macos/.build/debug/ply` opens the ply window, and `PLY_HOME=<dir>` keeps it and its plyd off the real data directory |
| `just check` | rustfmt, clippy `-D warnings`, rustdoc, check-rules, check-deps, Biome, tsc on `scripts/` |
| `just test` | `cargo nextest run`, the doctests, `bun test ./scripts` and the Swift app's tests (`swift test`) |
| `just deny` | cargo-deny: licences, advisories, the HTTP-client ban |
| `just dmg` | builds `dist/ply.app` and `dist/ply-<version>.dmg`: the app, `plyd` and `ply-hook` whole-program optimised |

## Documentation

- [Architecture](ARCHITECTURE.md): the three processes, the C1/C2/C3 boundaries, the module map and the layering rules.
- [Control channel](docs/control-channel.md) and [screen protocol](docs/screen-protocol.md): the two protocols
  between the app and plyd, byte for byte.
- [Agents](docs/agents.md): how Claude Code and Codex are launched and tracked, and the status state machine.
- [Terminal](docs/terminal.md): libghostty-vt, input encoding and the app's terminal view.
- [Keybindings](docs/keybindings.md) and [configuration](docs/configuration.md).
- [Development guide](docs/development.md): toolchain setup, the run directory and logs, running plyd in the
  foreground, how the gates work, and how to admit a dependency.
- [Performance and commissioning](docs/perf.md): the GPUI app measured against the React app it replaced, then the
  React app's journeys, P1–P5 and F1–F4, real-CLI runs and soak; both apps are gone, so it is all history.
