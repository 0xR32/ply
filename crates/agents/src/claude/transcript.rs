//! The images of Claude Code's transcripts, the one thing ply reads there: a prompt's record lists the numbers its
//! `[Image #N]` labels carry in `imagePasteIds`, in the order of its image blocks. A prompt typed while Claude works
//! is an `attachment` record with the same two fields.

use serde_json::Value;

use crate::image::{ImageLabel, PromptImage};

/// The image `label` names, when `line` is the record of its prompt; `None` for any other line, one still being written included.
pub fn prompt_image(line: &str, label: &ImageLabel) -> Option<PromptImage> {
    if !line.contains("\"imagePasteIds\"") {
        return None;
    }
    let record: Value = serde_json::from_str(line).ok()?;
    let (ids, blocks) = match record.get("attachment") {
        Some(queued) => (queued.get("imagePasteIds"), queued.get("prompt")),
        None => (
            record.get("imagePasteIds"),
            record.pointer("/message/content"),
        ),
    };
    let at = ids?
        .as_array()?
        .iter()
        .position(|id| id.as_u64() == Some(u64::from(label.number)))?;
    let source = blocks?
        .as_array()?
        .iter()
        .filter(|b| b["type"] == "image")
        .nth(at)?
        .get("source")?;
    PromptImage::decode(source["media_type"].as_str()?, source["data"].as_str()?)
}
