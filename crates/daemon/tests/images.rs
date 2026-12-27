//! `pane.image`: the image behind an `[Image #N]` on screen comes out of the CLI's own session file into the pane's run
//! directory, the newest when a label names several, and goes when the pane closes.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use std::io::Write;
use std::path::PathBuf;
use std::time::Duration;

use common::fake::{Fake, claude_session, hook_program, install};
use common::{Control, Sandbox, eventually};
use ply_proto::control::ErrorCode;
use serde_json::{Value, json};

const WAIT: Duration = Duration::from_secs(10);

// "one", "two" and "three" in base64.
const ONE: &str = "b25l";
const TWO: &str = "dHdv";
const THREE: &str = "dGhyZWU=";

fn agent_pane(sb: &Sandbox, c: &mut Control, ws: u64, cli: &str) -> u64 {
    let pane = c
        .call(
            "pane.create",
            json!({"workspace_id": ws, "cli": cli, "cwd": sb.home}),
        )
        .unwrap()["id"]
        .as_u64()
        .unwrap();
    let fake = Fake::ready(sb, pane);
    if cli == "codex" {
        fake.send("session");
    }
    assert!(eventually(WAIT, || {
        c.call("pane.list", json!({"workspace_id": ws}))
            .unwrap()
            .as_array()
            .unwrap()
            .iter()
            .any(|p| p["id"] == pane && p["session_ref"].is_string())
    }));
    pane
}

fn image(c: &mut Control, params: Value) -> Result<Vec<u8>, ErrorCode> {
    let path = c.call("pane.image", params).map_err(|e| e.code)?["path"]
        .as_str()
        .map(PathBuf::from)
        .unwrap();
    assert_eq!(path.extension().unwrap(), "png");
    Ok(std::fs::read(path).unwrap())
}

fn claude_line(number: u32, data: &str) -> String {
    let content = json!([{"type": "text", "text": format!("[Image #{number}]")}, {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": data}}]);
    json!({"type": "user", "imagePasteIds": [number], "message": {"role": "user", "content": content}})
        .to_string()
}

#[test]
fn a_claude_panes_image_comes_from_its_transcript_and_goes_with_the_pane() {
    let sb = Sandbox::new("img");
    install(&sb);
    hook_program();
    let _plyd = sb.start();
    let (mut c, ws) = sb.control();
    let pane = agent_pane(&sb, &mut c, ws, "claude");
    let ask = |n: u32| json!({"pane_id": pane, "number": n});
    assert_eq!(
        image(&mut c, ask(1)),
        Err(ErrorCode::NotFound),
        "nothing is saved yet"
    );

    let project = sb.home.join(".claude/projects/-example");
    std::fs::create_dir_all(&project).unwrap();
    let mut file =
        std::fs::File::create(project.join(format!("{}.jsonl", claude_session(pane)))).unwrap();
    writeln!(
        file,
        "{}\nnot json\n{}",
        claude_line(1, ONE),
        claude_line(2, TWO)
    )
    .unwrap();
    assert_eq!(image(&mut c, ask(1)).unwrap(), b"one");
    assert_eq!(image(&mut c, ask(2)).unwrap(), b"two");
    assert_eq!(image(&mut c, ask(3)), Err(ErrorCode::NotFound));

    writeln!(file, "{}", claude_line(1, THREE)).unwrap();
    assert_eq!(image(&mut c, ask(1)).unwrap(), b"three", "the newest");

    let images = sb.ply_home.join(format!("run/panes/{pane}/images"));
    assert_eq!(std::fs::read_dir(&images).unwrap().count(), 3);
    assert_eq!(image(&mut c, ask(1)).unwrap(), b"three");
    assert_eq!(
        std::fs::read_dir(&images).unwrap().count(),
        3,
        "asked again, it is the same file"
    );

    c.call("pane.close", json!({"pane_id": pane, "kill": true}))
        .unwrap();
    assert!(eventually(WAIT, || !images.exists()));
    assert_eq!(image(&mut c, ask(1)), Err(ErrorCode::NotFound));
}

#[test]
fn a_codex_panes_image_is_the_one_of_the_prompt_on_screen() {
    let sb = Sandbox::new("img-cx");
    install(&sb);
    let _plyd = sb.start();
    let (mut c, ws) = sb.control();
    let pane = agent_pane(&sb, &mut c, ws, "codex");
    for (text, data) in [
        ("[Image #1] first look", ONE),
        ("[Image #1] second look", TWO),
    ] {
        let content = json!([
            {"type": "input_text", "text": "<image name=[Image #1]>"},
            {"type": "input_image", "image_url": format!("data:image/png;base64,{data}")},
            {"type": "input_text", "text": "</image>"},
            {"type": "input_text", "text": text},
        ]);
        let record = json!({"type": "response_item", "payload": {"type": "message", "role": "user", "content": content}});
        Fake::ready(&sb, pane).send(&format!("record {record}"));
    }
    let ask = |prompt: &str| json!({"pane_id": pane, "number": 1, "prompt": prompt});
    assert!(eventually(WAIT, || image(
        &mut c,
        ask("[Image #1] second look")
    )
    .is_ok()));
    assert_eq!(
        image(&mut c, ask("[Image #1]\n  first look")).unwrap(),
        b"one"
    );
    assert_eq!(
        image(&mut c, ask("[Image #1]")).unwrap(),
        b"two",
        "the newest"
    );
    assert_eq!(
        image(&mut c, ask("[Image #1] third look")),
        Err(ErrorCode::NotFound)
    );
}

#[test]
fn a_shell_has_no_images() {
    let sb = Sandbox::new("img-sh");
    let _plyd = sb.start();
    let (mut c, ws) = sb.control();
    let pane = sb.shell(&mut c, ws);
    assert_eq!(
        image(&mut c, json!({"pane_id": pane, "number": 1})),
        Err(ErrorCode::NotFound)
    );
}
