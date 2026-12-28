//! Session resume (spec 6.2, 6.3 `lost`, 11.3, WP9): journey J6 with the fake CLIs (kill plyd, restart it, the panes
//! show `lost`, `pane.resume` brings them back), a resumed Claude pane started with `--worktree` relaunching with the
//! same option and directory, a pane without a conversation starting its CLI afresh, and F3 (finished sessions stay
//! in `session.list {include_closed:true}` with status, times and exit codes across app and plyd restarts).

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use std::time::Duration;

use common::fake::{
    Fake, IN_BACKGROUND, NOTHING_SAVED, WAIT_FOR_START, claude_payload, claude_session,
    codex_thread, hook_program, install, launches, refuse_resume, wait_status,
};
use common::{Control, Data, Sandbox, eventually};
use ply_proto::control::{ErrorCode, Event};
use ply_proto::pane::PaneStatus;
use serde_json::{Value, json};

const WAIT: Duration = Duration::from_secs(10);

fn create(c: &mut Control, ws: u64, params: Value) -> u64 {
    let mut p = json!({"workspace_id": ws});
    if let (Some(p), Some(extra)) = (p.as_object_mut(), params.as_object()) {
        p.extend(extra.clone());
    }
    c.call("pane.create", p).unwrap()["id"].as_u64().unwrap()
}

fn listed(c: &mut Control, ws: u64, pane: u64) -> Value {
    c.call("pane.list", json!({"workspace_id": ws}))
        .unwrap()
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["id"] == pane)
        .cloned()
        .unwrap_or(Value::Null)
}

fn wait_listed(c: &mut Control, ws: u64, pane: u64, key: &str, want: &Value) {
    let ok = eventually(WAIT, || listed(c, ws, pane)[key] == *want);
    assert!(
        ok,
        "pane {pane} {key} never became {want}: {}",
        listed(c, ws, pane)
    );
}

/// Turns `resume_sessions_on_start` off, so the next plyd leaves the agent panes `lost` for `pane.resume`.
fn keep_lost(c: &mut Control) {
    let mut settings = c.call("settings.get", json!({})).unwrap();
    settings["resume_sessions_on_start"] = json!(false);
    c.call("settings.set", json!({"settings": settings}))
        .unwrap();
}

#[test]
fn j6_killing_plyd_leaves_lost_panes_that_resume_brings_back() {
    let sb = Sandbox::new("j6");
    install(&sb);
    hook_program();
    let repo = sb.home.join("repo");
    std::fs::create_dir_all(&repo).unwrap();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(
        &mut c,
        ws,
        json!({"cli": "claude", "cwd": repo, "worktree": {"name": "feat-x"}}),
    );
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    let shell = create(&mut c, ws, json!({"cli": "shell", "cwd": sb.home}));
    Fake::ready(&sb, codex).send("session");
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    wait_listed(&mut c, ws, claude, "worktree_seen", &json!("feat-x"));
    wait_listed(
        &mut c,
        ws,
        codex,
        "session_ref",
        &json!(codex_thread(codex)),
    );
    keep_lost(&mut c);
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    for pane in [claude, codex] {
        let p = listed(&mut c, ws, pane);
        assert_eq!(p["status"], "lost", "{p}");
    }
    wait_listed(&mut c, ws, shell, "status", &json!("idle"));
    assert_eq!(listed(&mut c, ws, claude)["worktree_seen"], "feat-x");
    let (_, first) = Data::attach(&sb.data_socket(), claude, 80, 24).unwrap();
    assert!(matches!(first, ply_proto::data::Frame::Snapshot(_)));

    let resumed = c.call("pane.resume", json!({"pane_id": claude})).unwrap();
    assert!(
        matches!(resumed["status"].as_str(), Some("starting" | "idle")),
        "{resumed}"
    );
    wait_status(&mut c, claude, PaneStatus::Idle, WAIT);
    let launch = launches(&sb, "claude");
    let last = launch.last().unwrap();
    assert!(
        last.contains(&format!(
            "--worktree feat-x --resume {}",
            claude_session(claude)
        )),
        "{last}"
    );
    let worktree = std::fs::canonicalize(repo.join(".claude/worktrees/feat-x")).unwrap();
    assert!(
        last.contains(&format!("cwd={} ", worktree.display())),
        "{last}"
    );
    let spec: Value = serde_json::from_slice(
        &std::fs::read(sb.ply_home.join(format!("run/panes/{claude}/launch.json"))).unwrap(),
    )
    .unwrap();
    assert_eq!(
        spec["cwd"],
        json!(repo),
        "the same directory as the first launch"
    );
    assert_eq!(spec["worktree"], "feat-x");
    assert_eq!(spec["resume"], json!(claude_session(claude)));
    assert_eq!(launch.len(), 2, "one launch and one resume: {launch:?}");

    c.call("pane.resume", json!({"pane_id": codex})).unwrap();
    wait_status(&mut c, codex, PaneStatus::Idle, WAIT);
    let last = launches(&sb, "codex").last().cloned().unwrap();
    assert!(
        last.contains(&format!("resume {}", codex_thread(codex))),
        "{last}"
    );
    let fake = Fake::ready(&sb, codex);
    fake.send(&format!(
        "record {}",
        json!({"type": "turn_context", "payload": {"model": "gpt-example"}})
    ));
    assert!(
        c.wait_event(WAIT, |e| matches!(e, Event::PaneMeta(m) if m.pane_id == codex && m.model.as_deref() == Some("gpt-example")))
            .is_some(),
        "the resumed pane follows its thread's rollout again"
    );

    let mut d = sb.attach_ready(shell);
    d.input(b"echo back-$((40+2))\r").unwrap();
    assert!(
        d.pump_until(WAIT, |d| d.shows("back-42")).unwrap(),
        "R50: the shell reopened by itself"
    );
    let not_lost = c
        .call("pane.resume", json!({"pane_id": shell}))
        .unwrap_err();
    assert_eq!(not_lost.code, ErrorCode::InvalidState);

    let again = c
        .call("pane.resume", json!({"pane_id": claude}))
        .unwrap_err();
    assert_eq!(again.code, ErrorCode::InvalidState);
}

#[test]
fn a_restart_resumes_the_agent_sessions_by_itself() {
    let sb = Sandbox::new("autoresume");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    Fake::ready(&sb, codex).send("session");
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    wait_listed(
        &mut c,
        ws,
        codex,
        "session_ref",
        &json!(codex_thread(codex)),
    );
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    wait_listed(&mut c, ws, claude, "status", &json!("idle"));
    wait_listed(&mut c, ws, codex, "status", &json!("idle"));
    let claude_runs = launches(&sb, "claude");
    assert_eq!(
        claude_runs.len(),
        2,
        "one launch and one resume: {claude_runs:?}"
    );
    assert!(
        claude_runs[1].contains(&format!("--resume {}", claude_session(claude))),
        "{claude_runs:?}"
    );
    let codex_runs = launches(&sb, "codex");
    assert!(
        codex_runs
            .last()
            .unwrap()
            .contains(&format!("resume {}", codex_thread(codex))),
        "{codex_runs:?}"
    );
    assert_eq!(
        listed(&mut c, ws, claude)["cli"],
        "claude",
        "resumed, not reopened as a shell"
    );
}

#[test]
fn a_restart_brings_an_empty_agent_pane_back_as_its_own_cli() {
    let sb = Sandbox::new("emptyback");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    wait_listed(&mut c, ws, codex, "status", &json!("idle"));
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    refuse_resume(&sb, NOTHING_SAVED);
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    // Claude Code refuses the resume first; Codex never named a thread to resume.
    for (pane, cli, runs) in [(claude, "claude", 3), (codex, "codex", 2)] {
        assert!(
            eventually(WAIT, || launches(&sb, cli).len() == runs),
            "{cli}: {:?}",
            launches(&sb, cli)
        );
        wait_listed(&mut c, ws, pane, "status", &json!("idle"));
        let run = &launches(&sb, cli)[runs - 1];
        assert!(!run.contains("resume"), "nothing to resume: {run}");
        let p = listed(&mut c, ws, pane);
        assert_eq!(p["cli"], cli, "not a shell in its place: {p}");
        assert_eq!(p["exit_code"], Value::Null, "{p}");
    }
    let (mut d, first) = Data::attach(&sb.data_socket(), claude, 80, 24).unwrap();
    d.apply(&first, true).unwrap();
    assert!(
        !d.shows("No conversation found"),
        "the refused resume leaves nothing on screen: {:?}",
        d.screen()
    );
}

#[test]
fn a_restart_opens_a_session_that_runs_in_the_background_in_its_pane() {
    let sb = Sandbox::new("bgback");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let session = json!(claude_session(claude));
    wait_listed(&mut c, ws, claude, "session_ref", &session);
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    refuse_resume(&sb, IN_BACKGROUND);
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    assert!(
        eventually(WAIT, || launches(&sb, "claude").len() == 3),
        "{:?}",
        launches(&sb, "claude")
    );
    let run = &launches(&sb, "claude")[2];
    assert!(run.ends_with("argv=attach 396bbeeb"), "{run}");
    wait_listed(&mut c, ws, claude, "status", &json!("idle"));
    assert_eq!(listed(&mut c, ws, claude)["session_ref"], session);

    let prompt = claude_payload(
        claude,
        &sb.home,
        "UserPromptSubmit",
        json!({"prompt": "hello"}),
    );
    Fake::ready(&sb, claude).hook("UserPromptSubmit", &prompt);
    wait_listed(&mut c, ws, claude, "status", &json!("running"));
}

#[test]
fn a_background_copy_that_never_took_a_prompt_is_opened_and_not_replaced_by_an_empty_session() {
    let sb = Sandbox::new("bgcopy");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let session = json!(claude_session(claude));
    wait_listed(&mut c, ws, claude, "session_ref", &session);
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    refuse_resume(&sb, NOTHING_SAVED);
    let agents = json!([
        {"kind": "interactive", "sessionId": session, "pid": 1},
        {"kind": "background", "sessionId": "00000000-0000-4000-8000-0000000000ff", "id": "0b0b0b0b"},
        {"kind": "background", "sessionId": session, "id": "396bbeeb", "state": "failed"},
    ]);
    std::fs::write(sb.home.join("fake-claude-agents.json"), agents.to_string()).unwrap();
    let _plyd = sb.start();
    assert!(
        eventually(WAIT, || launches(&sb, "claude").len() == 3),
        "{:?}",
        launches(&sb, "claude")
    );
    let run = &launches(&sb, "claude")[2];
    assert!(run.ends_with("argv=attach 396bbeeb"), "{run}");
}

#[test]
fn a_resume_refused_for_any_other_reason_leaves_its_message_in_the_pane() {
    let sb = Sandbox::new("refused");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let session = json!(claude_session(claude));
    wait_listed(&mut c, ws, claude, "session_ref", &session);
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    refuse_resume(&sb, "The conversation cannot be read");
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    wait_listed(&mut c, ws, claude, "status", &json!("exited"));
    let p = listed(&mut c, ws, claude);
    assert_eq!(p["exit_code"], 1, "{p}");
    assert_eq!(p["session_ref"], session, "{p}");
    assert_eq!(launches(&sb, "claude").len(), 2, "no empty Claude Code");
    let (mut d, first) = Data::attach(&sb.data_socket(), claude, 80, 24).unwrap();
    d.apply(&first, true).unwrap();
    assert!(
        d.shows("The conversation cannot be read"),
        "{:?}",
        d.screen()
    );
}

#[test]
fn a_login_shell_too_slow_at_startup_still_gives_the_resume_its_path() {
    let sb = Sandbox::new("slowshell");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    drop(c);
    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();

    // Both startup probes (interactive login, then login) hang past their budget, as a cold shell just after login does.
    let profile = std::fs::read_to_string(sb.home.join(".profile")).unwrap();
    std::fs::write(
        sb.home.join(".profile"),
        format!(
            "n=$(cat \"$HOME/slow-probes\" 2>/dev/null || echo 0)\nif [ \"$n\" -gt 0 ]; then echo $((n - 1)) > \"$HOME/slow-probes\"; exec sleep 30; fi\n{profile}"
        ),
    )
    .unwrap();
    std::fs::write(sb.home.join("slow-probes"), "2").unwrap();
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    wait_listed(&mut c, ws, claude, "status", &json!("idle"));
    let claude_runs = launches(&sb, "claude");
    assert!(
        claude_runs
            .last()
            .unwrap()
            .contains(&format!("--resume {}", claude_session(claude))),
        "{claude_runs:?}"
    );
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    Fake::ready(&sb, codex);
}

#[test]
fn a_restart_does_not_send_the_first_prompt_of_a_session_that_never_started_again() {
    let sb = Sandbox::new("fresh");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let pane = create(
        &mut c,
        ws,
        json!({"cli": "claude", "cwd": sb.home, "prompt": WAIT_FOR_START}),
    );
    Fake::ready(&sb, pane);
    assert_eq!(listed(&mut c, ws, pane)["session_ref"], Value::Null);
    drop(c);
    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    let _plyd = sb.start();
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    wait_listed(&mut c, ws, pane, "status", &json!("idle"));
    assert_eq!(listed(&mut c, ws, pane)["cli"], "claude");
    let runs = launches(&sb, "claude");
    assert_eq!(runs.len(), 2, "{runs:?}");
    assert!(
        !runs[1].contains(WAIT_FOR_START) && !runs[1].contains("--resume"),
        "{runs:?}"
    );
}

#[test]
fn a_codex_pane_lost_mid_turn_resumes_idle_without_replaying_its_past_turns() {
    let sb = Sandbox::new("cx-mid");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    wait_status(&mut c, codex, PaneStatus::Idle, WAIT);
    let fake = Fake::ready(&sb, codex);
    let plan =
        json!({"plan": [{"step": "a", "status": "completed"}, {"step": "b", "status": "pending"}]});
    fake.send("session");
    fake.send(&format!(
        "record {}",
        json!({"type": "response_item", "payload": {"type": "function_call", "name": "update_plan", "arguments": plan.to_string(), "call_id": "call_example1"}})
    ));
    fake.send("turn task_started t8");
    fake.send("turn task_complete t8");
    fake.send("turn task_started t9");
    for status in [PaneStatus::Running, PaneStatus::Idle, PaneStatus::Running] {
        wait_status(&mut c, codex, status, WAIT);
    }
    keep_lost(&mut c);
    drop(c);

    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    let _plyd = sb.start();
    let (mut c, _) = sb.control();
    assert_eq!(listed(&mut c, ws, codex)["status"], "lost");
    c.call("pane.resume", json!({"pane_id": codex})).unwrap();
    let running = c.wait_event(
        Duration::from_secs(3),
        |e| matches!(e, Event::PaneStatus(s) if s.pane_id == codex && s.status == PaneStatus::Running),
    );
    assert!(
        running.is_none(),
        "the rollout's past turns replayed: {running:?}"
    );
    let pane = listed(&mut c, ws, codex);
    assert_eq!(
        pane["status"], "idle",
        "t9 never completed, yet the resumed pane is idle: {pane}"
    );
    assert_eq!(
        pane["progress"],
        json!({"done": 1, "total": 2}),
        "the plan comes from the past"
    );
}

#[test]
fn a_codex_conversation_resumes_in_the_folder_it_worked_in_last() {
    let sb = Sandbox::new("cx-dir");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    wait_status(&mut c, codex, PaneStatus::Idle, WAIT);
    let fake = Fake::ready(&sb, codex);
    let moved = std::fs::canonicalize(&sb.home).unwrap().join("moved");
    std::fs::create_dir(&moved).unwrap();
    fake.send("session");
    fake.send(&format!(
        "record {}",
        json!({"type": "turn_context", "payload": {"cwd": moved}})
    ));
    wait_listed(&mut c, ws, codex, "cwd", &json!(moved));
    keep_lost(&mut c);
    drop(c);

    let mut restart = || {
        plyd.child.kill().unwrap();
        plyd.child.wait().unwrap();
        plyd = sb.start();
        let (mut c, _) = sb.control();
        c.call("pane.resume", json!({"pane_id": codex})).unwrap();
        wait_status(&mut c, codex, PaneStatus::Idle, WAIT);
        launches(&sb, "codex").last().cloned().unwrap()
    };
    let last = restart();
    assert!(
        last.contains(&format!("cwd={} ", moved.display())),
        "{last}"
    );
    std::fs::remove_dir(&moved).unwrap();
    let last = restart();
    let nearest = moved.parent().unwrap();
    assert!(
        last.contains(&format!("cwd={} ", nearest.display())) && last.contains("resume "),
        "a deleted folder does not keep the conversation from resuming: {last}"
    );
    let (mut c, _) = sb.control();
    assert_eq!(listed(&mut c, ws, codex)["cwd"], json!(nearest));
}

#[test]
fn conversations_the_user_moved_resume_in_the_folder_they_moved_to() {
    let sb = Sandbox::new("rs-cd");
    install(&sb);
    hook_program();
    let home = std::fs::canonicalize(&sb.home).unwrap();
    let (repo, moved) = (home.join("repo"), home.join("moved"));
    std::fs::create_dir(&repo).unwrap();
    std::fs::create_dir_all(moved.join("sub")).unwrap();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(
        &mut c,
        ws,
        json!({"cli": "claude", "cwd": repo, "worktree": {"name": "feat-x"}}),
    );
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": repo}));
    for pane in [claude, codex] {
        wait_listed(&mut c, ws, pane, "status", &json!("idle"));
    }
    let fake = Fake::ready(&sb, claude);
    for project in [&repo, &moved] {
        fake.send(&format!(
            "statusline {}",
            json!({"session_id": claude_session(claude), "cwd": project,
                "workspace": {"current_dir": project, "project_dir": project}})
        ));
    }
    wait_listed(&mut c, ws, claude, "cwd", &json!(moved));
    let sub = moved.join("sub");
    fake.hook(
        "CwdChanged",
        &claude_payload(claude, &sub, "CwdChanged", json!({})),
    );
    wait_listed(&mut c, ws, claude, "cwd", &json!(sub));

    let fake = Fake::ready(&sb, codex);
    fake.send("session");
    let thread = json!(codex_thread(codex));
    wait_listed(&mut c, ws, codex, "session_ref", &thread);
    let (mut typing, _) = Data::attach(&sb.data_socket(), codex, 80, 24).unwrap();
    typing.input(b"\r").unwrap();
    wait_listed(&mut c, ws, codex, "status", &json!("running"));
    let fork = "00000000-0000-7000-8000-0000000000c1";
    fake.send(&format!("cd {fork} {}", moved.display()));
    wait_listed(&mut c, ws, codex, "session_ref", &json!(fork));
    drop(c);

    for folder in [&moved, &home] {
        if folder == &home {
            std::fs::remove_dir_all(&moved).unwrap();
        }
        plyd.child.kill().unwrap();
        plyd.child.wait().unwrap();
        plyd = sb.start();
        let mut c = Control::connect(&sb.control_socket()).unwrap();
        for (pane, cli, resume) in [
            (
                claude,
                "claude",
                format!("--resume {}", claude_session(claude)),
            ),
            (codex, "codex", format!("resume {fork}")),
        ] {
            wait_listed(&mut c, ws, pane, "status", &json!("idle"));
            let last = launches(&sb, cli).last().cloned().unwrap();
            assert!(
                last.contains(&format!("cwd={} ", folder.display())) && last.contains(&resume),
                "{last}"
            );
            assert!(!last.contains("--worktree"), "{last}");
        }
    }
}

#[test]
fn a_close_with_kill_during_a_resume_stops_the_resumed_process_and_closes_the_pane() {
    let sb = Sandbox::new("rs-kill");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    keep_lost(&mut c);
    drop(c);
    plyd.child.kill().unwrap();
    plyd.child.wait().unwrap();
    // Without a stored palette the resume waits for theme.set, which holds it before its process starts.
    std::fs::write(
        sb.ply_home.join("config.toml"),
        "resume_sessions_on_start = false\n",
    )
    .unwrap();
    let _plyd = sb.start();
    let mut resumer = Control::connect(&sb.control_socket()).unwrap();
    let resuming =
        std::thread::spawn(move || resumer.call("pane.resume", json!({"pane_id": claude})));
    let mut c = Control::connect(&sb.control_socket()).unwrap();
    wait_listed(&mut c, ws, claude, "status", &json!("starting"));
    c.call("pane.close", json!({"pane_id": claude, "kill": true}))
        .unwrap();
    c.call("theme.set", json!({"palette": common::theme()}))
        .unwrap();
    let resumed = resuming.join().unwrap().unwrap();
    assert_eq!(resumed["id"], claude, "the resume started a process");
    let removed = c.wait_event(
        WAIT,
        |e| matches!(e, Event::PaneRemoved(r) if r.pane_id == claude),
    );
    assert!(
        removed.is_some(),
        "the kill waited for the resumed process and closed the pane"
    );
    assert_eq!(listed(&mut c, ws, claude), Value::Null);
}

#[test]
fn f3_closed_sessions_keep_status_times_and_exit_codes_across_app_and_plyd_restarts() {
    let sb = Sandbox::new("f3");
    install(&sb);
    hook_program();
    let mut plyd = sb.start();
    let (mut c, ws) = sb.control();
    let claude = create(&mut c, ws, json!({"cli": "claude", "cwd": sb.home}));
    let codex = create(&mut c, ws, json!({"cli": "codex", "cwd": sb.home}));
    let shell = create(&mut c, ws, json!({"cli": "shell", "cwd": sb.home}));
    wait_listed(
        &mut c,
        ws,
        claude,
        "session_ref",
        &json!(claude_session(claude)),
    );
    Fake::ready(&sb, claude).send("exit 0");
    let fake = Fake::ready(&sb, codex);
    fake.send("session");
    wait_listed(
        &mut c,
        ws,
        codex,
        "session_ref",
        &json!(codex_thread(codex)),
    );
    fake.send("exit 2");
    let mut d = sb.attach_ready(shell);
    d.input(b"exit 3\r").unwrap();
    let want = [
        (claude, "claude", 0),
        (codex, "codex", 2),
        (shell, "shell", 3),
    ];
    for (pane, _, code) in want {
        wait_listed(&mut c, ws, pane, "exit_code", &json!(code));
        c.call("pane.close", json!({"pane_id": pane, "kill": false}))
            .unwrap();
    }
    drop(d);
    drop(c);

    let check = |c: &mut Control| {
        let open = c
            .call(
                "session.list",
                json!({"workspace_id": ws, "include_closed": false}),
            )
            .unwrap();
        assert_eq!(open, json!([]));
        let all = c
            .call(
                "session.list",
                json!({"workspace_id": ws, "include_closed": true}),
            )
            .unwrap();
        let all = all.as_array().unwrap();
        assert_eq!(all.len(), 3, "{all:?}");
        for (pane, cli, code) in want {
            let s = all.iter().find(|s| s["pane_id"] == pane).unwrap();
            assert_eq!(s["cli"], cli);
            assert_eq!(s["status"], "exited");
            assert_eq!(s["exit_code"], code);
            let created = s["created_at"].as_u64().unwrap();
            let closed = s["closed_at"].as_u64().unwrap();
            assert!(closed >= created, "{s}");
        }
        let session =
            |pane: u64| all.iter().find(|s| s["pane_id"] == pane).unwrap()["session_ref"].clone();
        assert_eq!(session(claude), json!(claude_session(claude)));
        assert_eq!(session(codex), json!(codex_thread(codex)));
        assert_eq!(session(shell), Value::Null);
    };
    let mut app = Control::connect(&sb.control_socket()).unwrap();
    check(&mut app);
    drop(app);
    assert!(plyd.stop().success());
    let _plyd = sb.start();
    let mut app = Control::connect(&sb.control_socket()).unwrap();
    check(&mut app);
}
