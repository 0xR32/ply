//! A prompt's images, as the CLIs keep them in their own session files: which one a label on screen names, and its bytes.

use crate::base64;

/// The `[Image #N]` a CLI shows for an image of a prompt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageLabel {
    pub(crate) number: u32,
    prompt: Option<String>,
}

impl ImageLabel {
    /// The label with number `number` in the prompt a screen shows as `prompt`, however it broke the lines; without one the number alone counts.
    pub fn new(number: u32, prompt: Option<&str>) -> Self {
        Self {
            number,
            prompt: prompt.map(squash),
        }
    }

    /// Whether the label stands in a prompt that reads `text`.
    pub(crate) fn is_in(&self, text: &str) -> bool {
        self.prompt
            .as_ref()
            .is_none_or(|p| squash(text).contains(p.as_str()))
    }
}

/// An image of a prompt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PromptImage {
    /// The file name extension of its format: `png`, `jpg`, `gif` or `webp`.
    pub extension: &'static str,
    /// The encoded image.
    pub bytes: Vec<u8>,
}

impl PromptImage {
    /// `None` for another media type, or data that is not base64.
    pub(crate) fn decode(media_type: &str, data: &str) -> Option<Self> {
        let extension = match media_type {
            "image/png" => "png",
            "image/jpeg" => "jpg",
            "image/gif" => "gif",
            "image/webp" => "webp",
            _ => return None,
        };
        Some(Self {
            extension,
            bytes: base64::decode(data, *b"+/")?,
        })
    }
}

fn squash(text: &str) -> String {
    text.split_whitespace().collect()
}
