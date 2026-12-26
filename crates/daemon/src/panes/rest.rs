//! Whether an agent process is at rest: it can be stopped and its session resumed without losing a turn, a dialog or
//! the user's unsent typing, which a reload onto the CLI's update or a new sign-in waits for.
//!
//! A pane is at rest once it has been `idle` for [`SETTLE`], [`SETTLE`] has passed since the user's last key or paste
//! ([`SETTLE_AFTER_ENTER`] after an Enter, so their own prompt goes first), nothing it started in the background will
//! wake it, and its input holds nothing the user typed since their last prompt. A pane `idle` only because its turn went
//! silent may still run it, so it counts once the turn's end is reported or the user stopped it with Esc or Ctrl+C,
//! which Claude Code does not report.
//!
//! Any key, raw input or paste of the user's marks the input as typed, except keys that add no text (Enter alone, ⇧Tab,
//! paging) and those that answer the CLI's dialog or question. Only Ctrl+C, Ctrl+U, the CLI acknowledging a prompt
//! (`Adapter::acknowledges_prompt`) or starting a new session clears it; the user's Enter does not, since it may add a
//! line to a draft or open a local command's picker. Plain data, driven by one pane task.

use std::time::{Duration, Instant};

use ply_agents::StatusSignal;
use ply_proto::pane::PaneStatus;

/// How long a pane must stay `idle`, and quiet after the user's last key, before it is at rest.
pub const SETTLE: Duration = Duration::from_secs(1);

/// How long a pane must stay quiet after the user pressed Enter in it.
pub const SETTLE_AFTER_ENTER: Duration = Duration::from_secs(3);

/// One agent process's rest; see the module docs.
#[derive(Debug)]
pub struct Rest {
    status: PaneStatus,
    /// Since when the pane is `idle` with its turn over.
    idle_since: Option<Instant>,
    quiet_until: Option<Instant>,
    typed: bool,
    background: bool,
    interrupted: bool,
}

/// Whether bytes written for one key clear the CLI's input: Ctrl+C or Ctrl+U, in the legacy or the kitty encoding.
fn clears_input(bytes: &[u8]) -> bool {
    bytes == b"\x03"
        || bytes == b"\x15"
        || bytes.starts_with(b"\x1b[99;5u")
        || bytes.starts_with(b"\x1b[117;5u")
}

/// Whether the bytes are a key that stops the CLI's turn: Esc or Ctrl+C.
fn interrupts(bytes: &[u8]) -> bool {
    matches!(bytes, b"\x1b" | b"\x1b[27u" | b"\x03") || bytes.starts_with(b"\x1b[99;5u")
}

/// Whether the bytes are a key that puts no text into the input: Enter alone in an empty one, ⇧Tab (the CLI's mode), Page Up and Page Down.
fn adds_no_text(bytes: &[u8]) -> bool {
    matches!(
        bytes,
        b"\r" | b"\x1b[13u" | b"\x1b[Z" | b"\x1b[9;2u" | b"\x1b[5~" | b"\x1b[6~"
    )
}

impl Rest {
    /// The rest of a new process in `status`.
    pub fn new(status: PaneStatus, now: Instant) -> Self {
        Self {
            status,
            idle_since: (status == PaneStatus::Idle).then_some(now),
            quiet_until: None,
            typed: false,
            background: false,
            interrupted: false,
        }
    }

    /// Whether the process can stop without losing anything; see the module docs.
    pub fn at_rest(&self, now: Instant) -> bool {
        self.rest_at().is_some_and(|at| at <= now)
    }

    /// When [`Rest::at_rest`] turns true if nothing else happens; `None` while the pane is not idle, may still run its turn, has work in the background or holds the user's typing.
    pub fn rest_at(&self) -> Option<Instant> {
        if self.typed || self.background {
            return None;
        }
        let settled = self.idle_since? + SETTLE;
        Some(self.quiet_until.map_or(settled, |q| q.max(settled)))
    }

    /// A status signal of the process, whether the adapter reads it as the CLI taking a prompt, and the pane's status after it.
    pub fn on_signal(
        &mut self,
        signal: &StatusSignal,
        acknowledges: bool,
        status: PaneStatus,
        now: Instant,
    ) {
        self.status = status;
        let ended = match signal {
            StatusSignal::Ready | StatusSignal::TurnComplete | StatusSignal::NoTurnStarted => true,
            StatusSignal::QuietTimeout => self.interrupted,
            _ => self.idle_since.is_some(),
        };
        self.idle_since =
            (status == PaneStatus::Idle && ended).then(|| self.idle_since.unwrap_or(now));
        if acknowledges {
            self.interrupted = false;
        }
        if acknowledges || matches!(signal, StatusSignal::Ready) {
            self.typed = false;
        }
    }

    /// Whether the CLI's own background work will start another turn (`AdapterSignal::Background`).
    pub fn on_background(&mut self, background: bool) {
        self.background = background;
    }

    /// Bytes the user's own key or raw input wrote to the pty.
    pub fn on_user_input(&mut self, bytes: &[u8], now: Instant) {
        if clears_input(bytes) {
            self.typed = false;
        } else if !self.answering() && !adds_no_text(bytes) {
            self.typed = true;
        }
        if interrupts(bytes) {
            self.interrupted = true;
            if self.status == PaneStatus::Idle {
                self.idle_since.get_or_insert(now);
            }
        }
        let quiet = if crate::osc::is_enter(bytes) {
            SETTLE_AFTER_ENTER
        } else {
            SETTLE
        };
        self.quiet(now + quiet);
    }

    /// The user pasted into the pane.
    pub fn on_user_paste(&mut self, now: Instant) {
        if !self.answering() {
            self.typed = true;
        }
        self.quiet(now + SETTLE);
    }

    /// Keys of the user's that go to the CLI's dialog or question, not into its prompt's input.
    fn answering(&self) -> bool {
        matches!(
            self.status,
            PaneStatus::WaitingPermission | PaneStatus::WaitingInput
        )
    }

    fn quiet(&mut self, until: Instant) {
        self.quiet_until = Some(self.quiet_until.map_or(until, |q| q.max(until)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(t0: Instant, ms: u64) -> Instant {
        t0 + Duration::from_millis(ms)
    }

    fn signal(
        r: &mut Rest,
        s: &StatusSignal,
        acknowledges: bool,
        status: PaneStatus,
        now: Instant,
    ) {
        r.on_signal(s, acknowledges, status, now);
    }

    /// A process that has shown its prompt and turned idle at `t0`.
    fn idle(t0: Instant) -> Rest {
        let mut r = Rest::new(PaneStatus::Starting, t0);
        signal(&mut r, &StatusSignal::Ready, false, PaneStatus::Idle, t0);
        r
    }

    #[test]
    fn a_pane_is_at_rest_once_settled_with_nothing_typed() {
        let t0 = Instant::now();
        let mut r = idle(t0);
        assert!(!r.at_rest(at(t0, 999)), "not yet settled");
        assert!(r.at_rest(at(t0, 1000)));
        r.on_user_input(b"draft", at(t0, 2000));
        assert!(!r.at_rest(at(t0, 9000)), "the user's unsent typing");
        assert_eq!(r.rest_at(), None);
        r.on_user_input(b"\x15", at(t0, 9000));
        assert!(!r.at_rest(at(t0, 9999)), "quiet after the user's last key");
        assert!(r.at_rest(at(t0, 10_000)), "Ctrl+U cleared the input");
        signal(
            &mut r,
            &StatusSignal::PromptSubmitted,
            true,
            PaneStatus::Running,
            at(t0, 11_000),
        );
        assert!(!r.at_rest(at(t0, 20_000)), "a turn runs");
        signal(
            &mut r,
            &StatusSignal::TurnComplete,
            false,
            PaneStatus::Idle,
            at(t0, 30_000),
        );
        assert_eq!(r.rest_at(), Some(at(t0, 31_000)), "settled anew");
    }

    #[test]
    fn ctrl_c_and_ctrl_u_clear_the_input_and_esc_does_not() {
        let t0 = Instant::now();
        let t = at(t0, 1000);
        for clear in [&b"\x03"[..], b"\x15", b"\x1b[99;5u", b"\x1b[117;5u"] {
            let mut r = idle(t0);
            r.on_user_input(b"x", t0);
            r.on_user_input(clear, t0);
            assert!(r.at_rest(t), "{clear:?} clears the input");
        }
        let mut r = idle(t0);
        r.on_user_input(b"\x1b", t0);
        assert!(
            !r.at_rest(at(t0, 5000)),
            "Esc can bring an interrupted prompt back into the input"
        );
    }

    #[test]
    fn keys_that_add_no_text_are_not_typing_and_keep_a_draft() {
        let t0 = Instant::now();
        for key in [&b"\x1b[Z"[..], b"\x1b[9;2u", b"\x1b[5~", b"\x1b[6~"] {
            let mut r = idle(t0);
            r.on_user_input(key, t0);
            assert!(r.at_rest(at(t0, 1000)), "{key:?} adds nothing");
            r.on_user_input(b"draft", t0);
            r.on_user_input(key, t0);
            assert!(!r.at_rest(at(t0, 5000)), "{key:?} clears nothing");
        }
    }

    #[test]
    fn work_in_the_background_holds_the_pane_until_it_is_done() {
        let t0 = Instant::now();
        let mut r = idle(t0);
        r.on_background(true);
        assert!(!r.at_rest(at(t0, 60_000)));
        r.on_background(false);
        assert!(r.at_rest(at(t0, 60_000)));
    }

    #[test]
    fn silence_ends_no_turn_unless_the_user_interrupted_it() {
        let t0 = Instant::now();
        let turn =
            |r: &mut Rest, signal_, status, ms| signal(r, signal_, false, status, at(t0, ms));
        let running = || {
            let mut r = idle(t0);
            signal(
                &mut r,
                &StatusSignal::PromptSubmitted,
                true,
                PaneStatus::Running,
                t0,
            );
            r
        };

        let mut r = running();
        turn(&mut r, &StatusSignal::QuietTimeout, PaneStatus::Idle, 5000);
        assert!(!r.at_rest(at(t0, 60_000)), "the turn may still run");
        r.on_user_input(b"\x1b[5~", at(t0, 60_000));
        turn(&mut r, &StatusSignal::KeyTyped, PaneStatus::Idle, 60_000);
        assert!(!r.at_rest(at(t0, 70_000)), "a key that ends nothing");
        turn(
            &mut r,
            &StatusSignal::TurnComplete,
            PaneStatus::Idle,
            70_000,
        );
        assert_eq!(r.rest_at(), Some(at(t0, 71_000)), "its Stop came after all");

        for stop in [&b"\x03"[..], b"\x1b[99;5u", b"\x1b", b"\x1b[27u"] {
            let mut before = running();
            before.on_user_input(stop, at(t0, 1000));
            turn(
                &mut before,
                &StatusSignal::QuietTimeout,
                PaneStatus::Idle,
                6000,
            );
            let mut after = running();
            turn(
                &mut after,
                &StatusSignal::QuietTimeout,
                PaneStatus::Idle,
                5000,
            );
            after.on_user_input(stop, at(t0, 6000));
            for mut r in [before, after] {
                r.on_user_input(b"\x15", at(t0, 7000));
                assert!(r.at_rest(at(t0, 8000)), "{stop:?} ends the turn");
                signal(
                    &mut r,
                    &StatusSignal::PromptSubmitted,
                    true,
                    PaneStatus::Running,
                    at(t0, 9000),
                );
                turn(
                    &mut r,
                    &StatusSignal::QuietTimeout,
                    PaneStatus::Idle,
                    14_000,
                );
                assert!(!r.at_rest(at(t0, 60_000)), "but not the next one");
            }
        }
    }

    #[test]
    fn a_users_enter_never_clears_their_typing_and_waits_longer() {
        let t0 = Instant::now();
        let t = at(t0, 5000);
        for draft in [
            &[&b"first line\\"[..], b"\r"][..],
            &[b"first line", b"\x1b\r"],
            &[b"/model", b"\r"],
            &[b"/model", b"\x1b[13u"],
        ] {
            let mut r = idle(t0);
            for keys in draft {
                r.on_user_input(keys, t0);
            }
            signal(
                &mut r,
                &StatusSignal::PromptSubmitted,
                false,
                PaneStatus::Running,
                t0,
            );
            signal(
                &mut r,
                &StatusSignal::NoTurnStarted,
                false,
                PaneStatus::Idle,
                t0,
            );
            assert!(
                !r.at_rest(t),
                "{draft:?}: a newline in a draft or a picker a local command opened"
            );
        }
        let mut r = idle(t0);
        r.on_user_input(b"\r", t0);
        assert!(!r.at_rest(at(t0, 2999)), "the user's own prompt goes first");
        assert!(
            r.at_rest(at(t0, 3000)),
            "Enter alone puts nothing into an empty input"
        );
    }

    #[test]
    fn keys_that_answer_a_dialog_are_not_typing_but_a_paste_is() {
        let t0 = Instant::now();
        let mut r = idle(t0);
        for (s, status) in [
            (
                StatusSignal::PermissionRequested {
                    call: None,
                    detail: None,
                },
                PaneStatus::WaitingPermission,
            ),
            (
                StatusSignal::InputRequested { detail: None },
                PaneStatus::WaitingInput,
            ),
        ] {
            signal(&mut r, &s, false, status, t0);
            r.on_user_input(b"1", t0);
            r.on_user_input(b"\r", t0);
        }
        signal(
            &mut r,
            &StatusSignal::TurnComplete,
            false,
            PaneStatus::Idle,
            t0,
        );
        assert!(r.at_rest(at(t0, 5000)));
        r.on_user_paste(at(t0, 5000));
        assert!(
            !r.at_rest(at(t0, 9000)),
            "a paste of the user's own fills the input"
        );
    }

    #[test]
    fn the_cli_taking_a_prompt_or_starting_a_session_clears_the_input() {
        let t0 = Instant::now();
        for (s, acknowledges) in [
            (StatusSignal::PromptSubmitted, true),
            (StatusSignal::TurnStarted, true),
            (StatusSignal::Ready, false),
        ] {
            let mut r = idle(t0);
            r.on_user_input(b"x", t0);
            signal(&mut r, &s, acknowledges, PaneStatus::Idle, t0);
            assert!(r.at_rest(at(t0, 1000)), "{s:?}");
        }
    }
}
