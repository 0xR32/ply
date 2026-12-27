//! `pane.image`: the image behind an `[Image #N]` label, taken out of the CLI's own session file into the pane's run directory.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{BufRead, BufReader, ErrorKind, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use ply_agents::{Adapter, ImageLabel, PromptImage, adapter};
use ply_proto::control::{ErrorCode, PaneImageParams};
use ply_proto::pane::{AgentCli, Cli, ImageFile, PaneId};

use crate::daemon::Shared;
use crate::error::{Result, io};
use crate::panes::registry::{MethodResult, internal_for, refuse};
use crate::tail::rollout_of;
use crate::usage::UsageSources;

/// Longest line of a session file read whole, more than any image a CLI takes; the pieces of a longer one hold no readable record.
const MAX_LINE_BYTES: u64 = 64 << 20;

/// Finds the newest image of the pane's session that the label names and answers its file; `not_found` while there is none.
pub async fn image(shared: &Shared, p: PaneImageParams) -> MethodResult<ImageFile> {
    let pane_id = p.pane_id;
    let (cli, session) = {
        let reg = shared.registry();
        let pane = &reg.require(pane_id)?.pane;
        (pane.cli, pane.session_ref.clone())
    };
    let none = || {
        refuse(
            ErrorCode::NotFound,
            format!("the session has no image #{}", p.number),
        )
    };
    let (Some(cli), Some(session)) = (agent(cli), session) else {
        return Err(none());
    };
    let label = ImageLabel::new(p.number, p.prompt.as_deref());
    let env = shared.login.get().base.clone();
    let dir = shared.paths.pane_dir(pane_id).join("images");
    let read = move || -> Result<Option<PathBuf>> {
        let Some(file) = session_file(pane_id, cli, &session, &env) else {
            return Ok(None);
        };
        let found = newest(&file, adapter(cli), &label).map_err(io("cannot read", &file))?;
        found.map(|image| keep(&dir, &image)).transpose()
    };
    match tokio::task::spawn_blocking(read).await {
        Ok(Ok(Some(path))) => Ok(ImageFile {
            path: path.to_string_lossy().into_owned(),
        }),
        Ok(Ok(None)) => Err(none()),
        Ok(Err(e)) => Err(internal_for(pane_id, "cannot get the image", &e)),
        Err(e) => {
            tracing::error!(pane_id, error = %e, "the image reader failed");
            Err(refuse(ErrorCode::Internal, "the image reader failed"))
        }
    }
}

fn agent(cli: Cli) -> Option<AgentCli> {
    match cli {
        Cli::Claude => Some(AgentCli::Claude),
        Cli::Codex => Some(AgentCli::Codex),
        Cli::Shell => None,
    }
}

/// The file `cli` keeps `session` in, found by the session's id alone, since a session can move between directories.
fn session_file(
    pane_id: PaneId,
    cli: AgentCli,
    session: &str,
    env: &BTreeMap<String, String>,
) -> Option<PathBuf> {
    if cli == AgentCli::Codex {
        let sessions = UsageSources::from_env(env).codex_sessions?;
        return rollout_of(pane_id, &sessions, session);
    }
    let dir = |key: &str| env.get(key).filter(|v| !v.is_empty()).map(PathBuf::from);
    let projects = dir("CLAUDE_CONFIG_DIR")
        .or_else(|| Some(dir("HOME")?.join(".claude")))?
        .join("projects");
    let name = format!("{session}.jsonl");
    // The id comes from the CLI: only a plain file name may be looked up.
    if Path::new(&name).file_name()? != name.as_str() {
        tracing::warn!(pane_id, session, "the session id is no file name");
        return None;
    }
    let entries = match fs::read_dir(&projects) {
        Ok(entries) => entries,
        Err(e) => {
            tracing::debug!(pane_id, dir = %projects.display(), error = %e, "cannot list Claude Code's projects");
            return None;
        }
    };
    entries
        .filter_map(|e| e.ok())
        .map(|e| e.path().join(&name))
        .filter_map(|path| Some((fs::metadata(&path).ok()?.modified().ok()?, path)))
        .max()
        .map(|(_, path)| path)
}

/// The last image in `file` that `label` names; reads the whole file, a line at a time.
fn newest(
    file: &Path,
    adapter: &dyn Adapter,
    label: &ImageLabel,
) -> std::io::Result<Option<PromptImage>> {
    let mut reader = BufReader::with_capacity(1 << 20, File::open(file)?);
    let mut line = Vec::new();
    let mut found = None;
    loop {
        line.clear();
        if reader
            .by_ref()
            .take(MAX_LINE_BYTES)
            .read_until(b'\n', &mut line)?
            == 0
        {
            return Ok(found);
        }
        if let Some(image) = std::str::from_utf8(&line)
            .ok()
            .and_then(|line| adapter.prompt_image(line, label))
        {
            found = Some(image);
        }
    }
}

/// The file of `image` in `dir`, named after its content, so that asking again writes nothing; a pane closed meanwhile gets none.
fn keep(dir: &Path, image: &PromptImage) -> Result<PathBuf> {
    static WRITES: AtomicU64 = AtomicU64::new(0);
    let mut hasher = DefaultHasher::new();
    image.bytes.hash(&mut hasher);
    let path = dir.join(format!("{:016x}.{}", hasher.finish(), image.extension));
    if path.exists() {
        return Ok(path);
    }
    match fs::create_dir(dir) {
        Err(e) if e.kind() != ErrorKind::AlreadyExists => {
            return Err(io("cannot create", dir)(e));
        }
        _ => {}
    }
    let part = dir.join(format!("{}.part", WRITES.fetch_add(1, Ordering::Relaxed)));
    fs::write(&part, &image.bytes).map_err(io("cannot write", &part))?;
    fs::rename(&part, &path).map_err(io("cannot rename", &part))?;
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Error;

    #[test]
    fn a_session_id_that_is_no_file_name_is_never_looked_up() {
        let env = BTreeMap::from([("HOME".to_owned(), "/Users/example".to_owned())]);
        for id in ["../../secret", "a/b", "/etc/x"] {
            assert_eq!(session_file(1, AgentCli::Claude, id, &env), None, "{id}");
        }
    }

    #[test]
    fn a_closed_pane_gets_no_file() {
        let gone = std::env::temp_dir().join(format!("ply-no-pane-{}/images", std::process::id()));
        let image = PromptImage {
            extension: "png",
            bytes: vec![1],
        };
        assert!(matches!(keep(&gone, &image), Err(Error::Io { .. })));
    }
}
