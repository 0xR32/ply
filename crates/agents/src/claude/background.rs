//! Claude Code's background sessions, through its own list: `claude agents --json --all` names each with the id
//! `claude attach` takes, also one whose process is gone (after a reboot) and has nothing saved that `--resume` finds.
//!
//! The list is read tolerantly: an entry counts when its `kind` is `background` and its `sessionId` and `id` are strings.

use std::path::Path;

use serde_json::Value;

use crate::adapter::utf8;
use crate::error::{Result, invalid, json};

/// `claude agents --json --all`: prints Claude Code's sessions, ended background ones included, as one JSON array and exits.
pub fn list_argv(program: &Path) -> Result<Vec<String>> {
    Ok(vec![
        utf8(program)?,
        "agents".to_owned(),
        "--json".to_owned(),
        "--all".to_owned(),
    ])
}

/// The id of the background session that `session` runs or ran as, from the output of [`list_argv`]; `None` when it is not one.
/// Fails with [`Error::Json`](crate::Error::Json) when the output is not JSON, or [`Error::InvalidPayload`](crate::Error::InvalidPayload) when it is not an array.
pub fn background_id(list: &[u8], session: &str) -> Result<Option<String>> {
    let list: Value = serde_json::from_slice(list).map_err(json("claude agents"))?;
    let entries = list
        .as_array()
        .ok_or_else(|| invalid("claude agents", "not a JSON array"))?;
    let text = |entry: &Value, key: &str| entry.get(key).and_then(Value::as_str).map(str::to_owned);
    Ok(entries
        .iter()
        .filter(|e| text(e, "kind").as_deref() == Some("background"))
        .find(|e| text(e, "sessionId").as_deref() == Some(session))
        .and_then(|e| text(e, "id")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Error;

    #[test]
    fn only_a_background_entry_of_the_session_names_an_id() {
        let list = br#"[{"kind":"interactive","sessionId":"a","pid":1},{"kind":"background","sessionId":"b","id":"0b","later":{}},{"kind":"background","sessionId":"c"},7]"#;
        for (session, id) in [("a", None), ("b", Some("0b")), ("c", None), ("d", None)] {
            assert_eq!(
                background_id(list, session).unwrap().as_deref(),
                id,
                "{session}"
            );
        }
        assert_eq!(background_id(b"[]", "b").unwrap(), None);
        assert!(matches!(
            background_id(b"no sessions", "b"),
            Err(Error::Json { .. })
        ));
        assert!(matches!(
            background_id(b"{}", "b"),
            Err(Error::InvalidPayload { .. })
        ));
    }
}
