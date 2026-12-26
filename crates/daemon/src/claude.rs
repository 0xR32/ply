//! Claude Code's own commands that print JSON and exit (`claude auth status`, `claude agents`), run for plyd rather than in a pane.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::process::Stdio;
use std::time::Duration;

use tokio::io::AsyncReadExt;
use tokio::process::Command;

use crate::daemon::Shared;

/// Longest a command may take before plyd gives up on it.
pub const ANSWER_TIMEOUT: Duration = Duration::from_secs(10);

/// Most bytes of a command's output read.
pub const MAX_ANSWER_BYTES: u64 = 1 << 20;

/// What `argv` prints, run in the login environment and the home directory, bounded by [`ANSWER_TIMEOUT`] and [`MAX_ANSWER_BYTES`].
/// Its exit status is not used, since `claude auth status` may report a signed-out state with a failure; errors: why there is no output, for the caller to log.
pub async fn answer(shared: &Shared, argv: &[String]) -> Result<Vec<u8>, String> {
    let [program, args @ ..] = argv else {
        return Err("no command to run".to_owned());
    };
    let env = shared.login.get().env_for(&BTreeMap::new());
    let home = env
        .get("HOME")
        .map_or_else(|| PathBuf::from("/"), PathBuf::from);
    let mut command = Command::new(program);
    command
        .args(args)
        .env_clear()
        .envs(&env)
        .current_dir(home)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    let run = async {
        let mut child = command.spawn()?;
        let mut out = Vec::new();
        if let Some(stdout) = child.stdout.take() {
            stdout.take(MAX_ANSWER_BYTES).read_to_end(&mut out).await?;
        }
        child.wait().await?;
        Ok::<_, std::io::Error>(out)
    };
    let name = format!("claude {}", args.join(" "));
    tokio::time::timeout(ANSWER_TIMEOUT, run)
        .await
        .map_err(|_| format!("{name} did not answer within {ANSWER_TIMEOUT:?}"))?
        .map_err(|e| format!("cannot run {name}: {e}"))
}
