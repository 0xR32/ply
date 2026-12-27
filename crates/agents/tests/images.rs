//! Prompt images out of the CLIs' session files: Claude Code's records name them by a number that counts through the
//! session, Codex's by one that starts over with every prompt, so its prompt text has to match too.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use ply_agents::{ImageLabel, PromptImage, adapter};
use ply_proto::pane::AgentCli;
use serde_json::{Value, json};

// "one", "two" and "three!" in base64, the last with padding.
const ONE: &str = "b25l";
const TWO: &str = "dHdv";
const THREE: &str = "dGhyZWUhIQ==";

fn png(bytes: &[u8]) -> Option<PromptImage> {
    Some(PromptImage {
        extension: "png",
        bytes: bytes.to_vec(),
    })
}

fn claude_block(data: &str) -> Value {
    json!({"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": data}})
}

fn claude(line: &str, number: u32) -> Option<PromptImage> {
    adapter(AgentCli::Claude).prompt_image(line, &ImageLabel::new(number, None))
}

#[test]
fn claude_numbers_a_prompts_images_in_the_order_it_holds_them() {
    let line = json!({
        "type": "user", "imagePasteIds": [4, 7],
        "message": {"role": "user", "content": [{"type": "text", "text": "[Image #4] or [Image #7]?"}, claude_block(ONE), claude_block(THREE)]},
    })
    .to_string();
    assert_eq!(claude(&line, 4), png(b"one"));
    assert_eq!(claude(&line, 7), png(b"three!!"));
    assert_eq!(claude(&line, 1), None);
}

#[test]
fn claude_keeps_a_prompt_typed_while_it_works_in_another_record() {
    let line = json!({
        "type": "attachment",
        "attachment": {"type": "queued_command", "imagePasteIds": [2], "prompt": [{"type": "text", "text": "[Image #2]"}, claude_block(TWO)]},
    })
    .to_string();
    assert_eq!(claude(&line, 2), png(b"two"));
}

#[test]
fn a_line_without_a_readable_image_has_none() {
    let bmp = json!({
        "type": "user", "imagePasteIds": [1],
        "message": {"content": [{"type": "image", "source": {"type": "base64", "media_type": "image/x-other", "data": ONE}}]},
    });
    let broken = json!({
        "type": "user", "imagePasteIds": [1],
        "message": {"content": [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "b2*l"}}]},
    });
    let elsewhere =
        json!({"type": "user", "imagePasteIds": [1], "message": {"content": "[Image #1]"}});
    for line in [&bmp, &broken, &elsewhere] {
        assert_eq!(claude(&line.to_string(), 1), None, "{line}");
    }
    let whole =
        json!({"type": "user", "imagePasteIds": [1], "message": {"content": [claude_block(ONE)]}})
            .to_string();
    assert_eq!(
        claude(&whole[..whole.len() - 9], 1),
        None,
        "a line still being written"
    );
    assert_eq!(claude("", 1), None);
}

fn codex_prompt(text: &str, images: &[(u32, &str)]) -> String {
    let mut content = Vec::new();
    for (number, data) in images {
        content.push(json!({"type": "input_text", "text": format!("<image name=[Image #{number}] path=\"/tmp/example.png\">")}));
        content.push(
            json!({"type": "input_image", "image_url": format!("data:image/png;base64,{data}")}),
        );
        content.push(json!({"type": "input_text", "text": "</image>"}));
    }
    content.push(json!({"type": "input_text", "text": text}));
    json!({"type": "response_item", "payload": {"type": "message", "role": "user", "content": content}})
        .to_string()
}

fn codex(line: &str, number: u32, prompt: &str) -> Option<PromptImage> {
    adapter(AgentCli::Codex).prompt_image(line, &ImageLabel::new(number, Some(prompt)))
}

#[test]
fn codex_images_go_by_their_number_and_the_prompt_on_screen() {
    let line = codex_prompt(
        "[Image #1]  and [Image #2]  which is better\nfor the front page?",
        &[(1, ONE), (2, THREE)],
    );
    let shown = "[Image #1]  and [Image #2]  which is\n  better\n  for the front page?";
    assert_eq!(codex(&line, 1, shown), png(b"one"));
    assert_eq!(codex(&line, 2, shown), png(b"three!!"));
    assert_eq!(codex(&line, 3, shown), None);
    assert_eq!(codex(&line, 1, "[Image #1]  why is this exited"), None);
}

#[test]
fn codex_images_a_tool_made_are_not_a_prompts() {
    let line = json!({
        "type": "response_item",
        "payload": {"type": "function_call_output", "output": [
            {"type": "input_text", "text": "<image name=[Image #1]>"}, {"type": "input_image", "image_url": format!("data:image/png;base64,{ONE}")},
        ]},
    })
    .to_string();
    assert_eq!(codex(&line, 1, ""), None);
}
