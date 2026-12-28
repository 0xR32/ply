//! Starting pane processes: `pane.create`, `pane.resume`, and the tasks of panes restored from the database.
//!
//! A spawn waits until plyd knows the palette (R-R4: the terminal answers colour queries from it before the child's
//! first byte), resolves the program (the login shell for shell panes, the CLI on the login `PATH` otherwise, or
//! `cli_not_found`), checks the CLI's version from its install metadata without running it (C7, `cli_too_old`; an
//! unknown version is logged and allowed), builds argv and env (shell: `<shell> -l`; agents: ply-agents' launch
//! spec), writes the generated files and `launch.json` into `run/panes/<id>/` (mode 0700, files 0600, Ruling R6),
//! sizes a new engine to the last known view, starts the pane's task with the spec (so the agent integration exists
//! before the child's first hook) and only then starts the child, which the task adopts before `pane.added` goes out.
//! A failed spawn leaves no pane behind.
//!
//! `pane.resume` (spec 6.2, 11.3, WP9) relaunches a `lost` pane into the same pane and terminal: an agent pane with a
//! stored session id runs its CLI again from `launch.json` with `--resume <session_id>` (Claude) or `resume
//! <thread_uuid>` (Codex), in the stored directory and with the original `--worktree` option; one that never reported a
//! session, or whose CLI saved nothing of it, starts its CLI afresh there, and a shell reopens in its last directory.

use std::collections::BTreeMap;
use std::io::{ErrorKind, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use ply_agents::claude::background::{background_id, list_argv};
use ply_agents::{CliVersion, LAUNCH_FILE, LaunchRequest, LaunchSpec, Refusal, adapter};
use ply_proto::control::{ErrorCode, PaneCreateParams};
use ply_proto::pane::{AgentCli, Cli, Pane, PaneId, PaneStatus, Settings, Updating};
use ply_term::{Engine, Palette};
use serde_json::Value;
use tokio::sync::{mpsc, oneshot};

use crate::branch;
use crate::claude;
use crate::daemon::{Shared, unix_now};
use crate::panes::pane::{PaneCmd, PaneSeed, Started, fallback_palette, spawn_task};
use crate::panes::registry::{MethodResult, NewPane, PaneEntry, internal_for, refuse};
use crate::paths::create_private_dir;
use crate::pty::{Geometry, SpawnSpec, spawn_pane};

/// Longest a spawn waits for the first `theme.set`.
pub const PALETTE_WAIT: Duration = Duration::from_secs(5);

/// Longest a spawn waits for the pane task to adopt the new process.
pub const ADOPT_WAIT: Duration = Duration::from_secs(5);

/// `pane.create`: validates, spawns, announces `pane.added` and returns the pane (see the module docs).
/// Fails with `bad_request`, `not_found`, `tab_full`, `cli_not_found`, `cli_too_old`, `invalid_state`, `spawn_failed`, `shutting_down`.
pub async fn create(shared: &Arc<Shared>, p: PaneCreateParams) -> MethodResult<Pane> {
    if shared.is_stopping() {
        return Err(refuse(ErrorCode::ShuttingDown, "plyd is shutting down"));
    }
    let cwd = Path::new(&p.cwd);
    if !cwd.is_absolute() {
        return Err(refuse(ErrorCode::BadRequest, "cwd must be absolute"));
    }
    if !cwd.is_dir() {
        return Err(refuse(
            ErrorCode::BadRequest,
            format!("{} is not a directory", p.cwd),
        ));
    }
    if p.worktree.is_some() && p.cli != Cli::Claude {
        return Err(refuse(
            ErrorCode::BadRequest,
            "worktree is for claude panes only",
        ));
    }
    if p.prompt.is_some() && p.cli == Cli::Shell {
        return Err(refuse(
            ErrorCode::BadRequest,
            "a shell pane takes no prompt",
        ));
    }
    let palette = wait_palette(shared, None).await?;
    let (program, version) = resolve_program(shared, None, p.cli).await?;
    let settings = shared.registry().settings();
    let title = default_title(p.cli, &shared.login.get().shell);
    let new = NewPane {
        workspace_id: p.workspace_id,
        tab_id: p.tab_id,
        tab_name: None,
        cli: p.cli,
        cwd: &p.cwd,
        title: &title,
        status: initial_status(p.cli),
    };
    let options = LaunchOptions {
        program: &program,
        cwd,
        settings: &settings,
        worktree: p.worktree.as_ref().map(|w| w.name.as_str()),
        resume: None,
        attach: None,
        prompt: p.prompt.as_deref(),
    };
    open(shared, &new, &palette, version, |pane_id| {
        build_launch(shared, pane_id, p.cli, &options)
    })
    .await
}

/// A pane running `argv` instead of a shell, in a new tab named `tab_name` of `workspace_id` (`claude auth login`, `codex login`); it is a shell pane in every other way, so it comes back as one after a plyd restart.
/// Fails with `bad_request`, `not_found`, `invalid_state`, `spawn_failed`, `shutting_down`.
pub async fn create_command(
    shared: &Arc<Shared>,
    workspace_id: u64,
    cwd: &Path,
    tab_name: &str,
    title: &str,
    argv: Vec<String>,
) -> MethodResult<Pane> {
    if shared.is_stopping() {
        return Err(refuse(ErrorCode::ShuttingDown, "plyd is shutting down"));
    }
    let Some(cwd_text) = cwd.to_str().filter(|_| cwd.is_absolute() && cwd.is_dir()) else {
        return Err(refuse(
            ErrorCode::BadRequest,
            format!("{} is not an absolute directory", cwd.display()),
        ));
    };
    let palette = wait_palette(shared, None).await?;
    let new = NewPane {
        workspace_id,
        tab_id: None,
        tab_name: Some(tab_name),
        cli: Cli::Shell,
        cwd: cwd_text,
        title,
        status: initial_status(Cli::Shell),
    };
    open(shared, &new, &palette, None, |pane_id| {
        let spec = LaunchSpec {
            cli: Cli::Shell,
            argv,
            env: terminal_env(),
            cwd: cwd_text.to_owned(),
            worktree: None,
            resume: None,
        };
        write_launch(shared, pane_id, spec, &[])
    })
    .await
}

/// Records `new`, builds its launch spec with `launch`, spawns it and announces `pane.added`; a failure leaves no pane behind.
async fn open(
    shared: &Arc<Shared>,
    new: &NewPane<'_>,
    palette: &Palette,
    version: Option<CliVersion>,
    launch: impl FnOnce(PaneId) -> MethodResult<LaunchSpec>,
) -> MethodResult<Pane> {
    let settings = shared.registry().settings();
    let pane = shared.registry().insert_pane(new, unix_now())?;
    let geometry = shared.geometry();
    let prepared = launch(pane.id).and_then(|spec| {
        new_engine(pane.id, geometry, palette, &settings).map(|engine| (spec, engine))
    });
    let (spec, engine) = match prepared {
        Ok(parts) => parts,
        Err(e) => {
            abandon(shared, pane.id, None).await;
            return Err(e);
        }
    };
    let handle = spawn_task(
        Arc::clone(shared),
        PaneSeed {
            id: pane.id,
            cli: new.cli,
            default_title: new.title.to_owned(),
            engine,
            geometry,
            launch: Some(spec.clone()),
            exited: None,
        },
    );
    shared.registry().set_handle(pane.id, handle.clone());
    if let Err(e) = start(shared, pane.id, &spec, geometry, &handle).await {
        abandon(shared, pane.id, Some(&handle)).await;
        return Err(e);
    }
    let pane = {
        let mut reg = shared.registry();
        reg.set_cli_version(pane.id, version);
        reg.announce(pane.id, handle);
        reg.entry(pane.id).map_or(pane, |e| e.pane.clone())
    };
    shared.update_power();
    Ok(pane)
}

/// Removes a pane whose process never started: its task, its record and its run directory.
async fn abandon(shared: &Shared, pane_id: PaneId, handle: Option<&mpsc::Sender<PaneCmd>>) {
    if let Some(handle) = handle
        && handle.send(PaneCmd::Stop).await.is_err()
    {
        tracing::debug!(
            pane_id,
            "the task of the pane that failed to start had stopped"
        );
    }
    shared.registry().discard_pane(pane_id);
    remove_pane_dir(pane_id, &shared.paths.pane_dir(pane_id));
}

/// Spawns `spec` and waits until the pane task adopted it (and published the pane's state).
async fn start(
    shared: &Shared,
    pane_id: PaneId,
    spec: &LaunchSpec,
    geometry: Geometry,
    handle: &mpsc::Sender<PaneCmd>,
) -> MethodResult<()> {
    let (adopted, done) = oneshot::channel();
    let mut started = spawn(shared, pane_id, spec, geometry)?;
    started.adopted = Some(adopted);
    let gone = || {
        tracing::error!(
            pane_id,
            "the pane task is gone; the new process is orphaned"
        );
        refuse(ErrorCode::Internal, "the pane task is gone")
    };
    if handle
        .send(PaneCmd::Start(Box::new(started)))
        .await
        .is_err()
    {
        return Err(gone());
    }
    match tokio::time::timeout(ADOPT_WAIT, done).await {
        Ok(Ok(())) => Ok(()),
        Ok(Err(_)) => Err(gone()),
        Err(_) => {
            tracing::warn!(
                pane_id,
                "the pane task took over {ADOPT_WAIT:?} to adopt its process"
            );
            Ok(())
        }
    }
}

/// `pane.resume`: relaunches a `lost` pane from its `launch.json`, resuming the CLI session when one was reported.
/// Fails with `not_found`, `invalid_state` (the pane is not lost, or no palette), `cli_not_found`, `spawn_failed`.
pub async fn resume(shared: &Arc<Shared>, pane_id: PaneId) -> MethodResult<Pane> {
    if shared.is_stopping() {
        return Err(refuse(ErrorCode::ShuttingDown, "plyd is shutting down"));
    }
    let handle = {
        let reg = shared.registry();
        let entry = reg.require(pane_id)?;
        entry.handle.clone()
    };
    let Some(handle) = handle else {
        return Err(refuse(ErrorCode::InvalidState, "the pane has no task"));
    };
    let pane = shared
        .registry()
        .begin_resume(pane_id, PaneStatus::Starting, unix_now())?;
    tracing::info!(pane_id, session = ?pane.session_ref, "resuming the pane");
    let resumed = relaunch(shared, &pane, &handle, &Start::Resume).await;
    end_relaunch(shared, pane_id, &handle, resumed.is_ok()).await;
    resumed?;
    let reg = shared.registry();
    Ok(reg.entry(pane_id).map_or(pane, |e| e.pane.clone()))
}

/// Ends a `pane.resume` or a reload (see [`Registry::end_resume`](crate::panes::registry::Registry::end_resume)), closing a pane whose close waited for a process that did not start.
async fn end_relaunch(
    shared: &Shared,
    pane_id: PaneId,
    handle: &mpsc::Sender<PaneCmd>,
    started: bool,
) {
    let close = shared.registry().end_resume(pane_id, started, unix_now());
    if close {
        tracing::info!(
            pane_id,
            "the resume failed after a close was asked for; closing the pane"
        );
        let closed = shared.registry().close_pane(pane_id, unix_now());
        match closed {
            Ok(_) => {
                if handle.send(PaneCmd::Stop).await.is_err() {
                    tracing::debug!(pane_id, "the pane task had stopped");
                }
                remove_pane_dir(pane_id, &shared.paths.pane_dir(pane_id));
            }
            Err(e) => {
                tracing::warn!(pane_id, error = %e.msg, "cannot close the pane after its failed resume");
            }
        }
    }
    shared.update_power();
}

/// Moves every agent pane whose process runs another version of its CLI than the install on the login `PATH` now names
/// onto that version, each once at rest; a version unknown or below the minimum moves no pane.
pub async fn reload_updated(shared: &Shared) -> Updating {
    let mut installed = Vec::new();
    for cli in [AgentCli::Claude, AgentCli::Codex] {
        if let Some(version) = installed_version(shared, cli).await {
            installed.push((cli, version));
        }
    }
    let updating = reload_at_rest(shared, |entry| {
        !entry.resuming
            && installed.iter().any(|(cli, version)| {
                agent_cli(entry.pane.cli) == Some(*cli)
                    && entry.cli_version.as_ref().is_some_and(|v| v != version)
            })
    })
    .await;
    if updating != Updating::default() {
        tracing::info!(
            ?installed,
            ?updating,
            "moving panes onto their CLI's update"
        );
    }
    updating
}

/// Tells the live panes `wanted` picks to restart their CLI in place once at rest ([`PaneCmd::ReloadAtRest`]).
pub async fn reload_at_rest(shared: &Shared, wanted: impl Fn(&PaneEntry) -> bool) -> Updating {
    let handles: Vec<_> = {
        let reg = shared.registry();
        reg.live_panes()
            .into_iter()
            .filter_map(|id| reg.entry(id))
            .filter(|entry| wanted(entry))
            .filter_map(|entry| Some((entry.pane.id, entry.handle.clone()?)))
            .collect()
    };
    let mut told = Updating::default();
    for (pane_id, handle) in handles {
        let (answer, due) = oneshot::channel();
        if handle.send(PaneCmd::ReloadAtRest(answer)).await.is_err() {
            tracing::debug!(pane_id, "the pane task had stopped before the reload");
        }
        match due.await {
            Ok(true) => told.restarting += 1,
            Ok(false) => told.waiting += 1,
            Err(_) => tracing::debug!(pane_id, "no agent process to restart"),
        }
    }
    told
}

/// How a relaunch starts a pane's agent CLI.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Start {
    /// Resuming the pane's session, or afresh when it has none.
    Resume,
    /// As a new session.
    Fresh,
    /// On the background session with this id, which the pane's session runs as.
    Attach(String),
}

/// Relaunches a pane whose task stopped its process, or saw it refuse a resume, once `exited` is answered; `Ok(false)` when the task gave up the reload or the pane closed.
async fn relaunch_stopped(
    shared: &Arc<Shared>,
    pane_id: PaneId,
    handle: &mpsc::Sender<PaneCmd>,
    exited: oneshot::Receiver<()>,
    from: &Start,
) -> MethodResult<bool> {
    if exited.await.is_err() {
        shared.registry().end_resume(pane_id, true, unix_now());
        return Ok(false);
    }
    let pane = shared.registry().require(pane_id)?.pane.clone();
    let resumed = relaunch(shared, &pane, handle, from).await;
    end_relaunch(shared, pane_id, handle, resumed.is_ok()).await;
    resumed.map(|()| true)
}

/// The second half of a reload the pane task started ([`PaneCmd::ReloadAtRest`]): once its process exited, the pane starts its CLI as `from` says, now on the CLI's update or new sign-in; also how it goes on after a refused resume.
pub async fn resume_reloaded(
    shared: Arc<Shared>,
    pane_id: PaneId,
    exited: oneshot::Receiver<()>,
    from: Start,
) {
    let Some(handle) = shared.registry().handle_of(pane_id) else {
        tracing::debug!(pane_id, "the pane closed before it could restart");
        return;
    };
    match relaunch_stopped(&shared, pane_id, &handle, exited, &from).await {
        Ok(true) => {
            tracing::info!(pane_id, ?from, "the pane restarted");
        }
        Ok(false) => {
            tracing::info!(pane_id, "the pane closed before it restarted");
        }
        Err(e) => {
            tracing::warn!(pane_id, error = %e.msg, "cannot restart the pane; it stays lost");
        }
    }
}

/// How a pane goes on after its CLI refused to resume its session: on the background session that is, or as a new session when nothing was saved.
pub async fn resume_refused(
    shared: Arc<Shared>,
    pane_id: PaneId,
    exited: oneshot::Receiver<()>,
    refusal: Refusal,
) {
    let from = match refusal {
        Refusal::InBackground(id) => Start::Attach(id),
        // A background copy that took no prompt yet is not saved as a session, though Claude Code's list still opens it.
        Refusal::NothingSaved => background_session(&shared, pane_id)
            .await
            .map_or(Start::Fresh, Start::Attach),
    };
    resume_reloaded(shared, pane_id, exited, from).await;
}

/// The background session Claude Code's own list has for the pane's session; `None` without one or when the list cannot be read.
async fn background_session(shared: &Shared, pane_id: PaneId) -> Option<String> {
    let session = shared.registry().entry(pane_id)?.pane.session_ref.clone()?;
    let (program, _) = resolve_program(shared, Some(pane_id), Cli::Claude)
        .await
        .ok()?;
    let found = async {
        let argv = list_argv(&program).map_err(|e| e.to_string())?;
        let list = claude::answer(shared, &argv).await?;
        background_id(&list, &session).map_err(|e| e.to_string())
    };
    match found.await {
        Ok(id) => id,
        Err(e) => {
            tracing::warn!(pane_id, error = %e, "cannot tell whether the session is in the background");
            None
        }
    }
}

/// The pane's session moved to `cwd`: it relaunches there, without the worktree option.
pub fn moved(shared: &Shared, pane_id: PaneId, cwd: String) {
    let stored = stored_launch(shared, pane_id).and_then(|spec| {
        let spec = LaunchSpec {
            cwd,
            worktree: None,
            ..spec
        };
        write_launch(shared, pane_id, spec, &[]).map_err(|e| e.msg)
    });
    if let Err(e) = stored {
        tracing::warn!(pane_id, error = %e, "the session will resume in the directory it was moved from");
    }
}

fn stored_launch(shared: &Shared, pane_id: PaneId) -> Result<LaunchSpec, String> {
    let bytes = std::fs::read(shared.paths.pane_dir(pane_id).join(LAUNCH_FILE))
        .map_err(|e| e.to_string())?;
    LaunchSpec::from_json(&bytes).map_err(|e| e.to_string())
}

/// Launches the pane's next process from its `launch.json`: its CLI as `from` says, or a login shell.
async fn relaunch(
    shared: &Arc<Shared>,
    pane: &Pane,
    handle: &tokio::sync::mpsc::Sender<PaneCmd>,
    from: &Start,
) -> MethodResult<()> {
    let pane_id = pane.id;
    let stored = match stored_launch(shared, pane_id) {
        Ok(spec) => spec,
        Err(e) => {
            tracing::warn!(pane_id, error = %e, "no usable launch.json to resume from");
            return Err(refuse(
                ErrorCode::SpawnFailed,
                format!("no stored launch spec for pane {pane_id}: {e}"),
            ));
        }
    };
    wait_palette(shared, Some(pane_id)).await?;
    let settings = shared.registry().settings();
    let cwd = if stored.cli == Cli::Claude {
        // The pane's own is wherever the agent's last command went.
        &stored.cwd
    } else {
        &pane.cwd
    };
    let cwd = Path::new(cwd)
        .ancestors()
        .find(|dir| dir.is_dir())
        .unwrap_or(Path::new("/"));
    let (spec, version) = if stored.cli != Cli::Shell {
        let (program, version) = resolve_program(shared, Some(pane_id), stored.cli).await?;
        let options = LaunchOptions {
            program: &program,
            cwd,
            settings: &settings,
            worktree: stored.worktree.as_deref(),
            resume: pane
                .session_ref
                .as_deref()
                .filter(|_| *from != Start::Fresh),
            attach: match from {
                Start::Attach(id) => Some(id),
                Start::Resume | Start::Fresh => None,
            },
            prompt: None,
        };
        (
            build_launch(shared, pane_id, stored.cli, &options)?,
            version,
        )
    } else {
        let login = shared.login.get();
        let options = LaunchOptions {
            program: &login.shell,
            cwd,
            settings: &settings,
            worktree: None,
            resume: None,
            attach: None,
            prompt: None,
        };
        (build_launch(shared, pane_id, Cli::Shell, &options)?, None)
    };
    if spec.cli != Cli::Claude {
        shared.registry().set_cwd(pane_id, &spec.cwd);
    }
    shared.set_status(pane_id, initial_status(spec.cli), None);
    if handle
        .send(PaneCmd::Launch(Box::new(spec.clone())))
        .await
        .is_err()
    {
        tracing::error!(pane_id, "the pane task is gone; cannot resume");
        return Err(refuse(ErrorCode::Internal, "the pane task is gone"));
    }
    if let Err(e) = start(shared, pane_id, &spec, shared.geometry(), handle).await {
        if handle.send(PaneCmd::LaunchFailed).await.is_err() {
            tracing::debug!(pane_id, "the pane task had stopped");
        }
        return Err(e);
    }
    shared.registry().set_cli_version(pane_id, version);
    Ok(())
}

/// Gives every pane loaded from the database (all `lost` or `exited`) a task with an empty terminal, so a client
/// can attach to it and see its status.
pub fn restore(shared: &Arc<Shared>) {
    let (panes, settings, palette) = {
        let reg = shared.registry();
        let all: Vec<Pane> = reg
            .workspaces()
            .iter()
            .filter_map(|w| reg.panes_of(w.id).ok())
            .flatten()
            .collect();
        (all, reg.settings(), reg.palette().map(Palette::from_theme))
    };
    let palette = palette.unwrap_or_else(fallback_palette);
    let geometry = shared.geometry();
    for pane in panes {
        let engine = match new_engine(pane.id, geometry, &palette, &settings) {
            Ok(engine) => engine,
            Err(e) => {
                tracing::error!(pane_id = pane.id, error = %e.msg, "cannot create a terminal for a restored pane");
                continue;
            }
        };
        let handle = spawn_task(
            Arc::clone(shared),
            PaneSeed {
                id: pane.id,
                cli: pane.cli,
                default_title: default_title(pane.cli, &shared.login.get().shell),
                engine,
                geometry,
                launch: None,
                exited: (pane.status == PaneStatus::Exited).then_some(pane.exit_code.unwrap_or(0)),
            },
        );
        shared.registry().set_handle(pane.id, handle);
        branch::lookup(shared, pane.id, pane.cwd);
    }
}

/// Relaunches the `lost` panes at plyd's start: those with no session afresh (R50, spec 11.3), and with `resume_sessions_on_start` the rest through their CLI's resume; run after binding, since a first start may wait for `theme.set`.
pub async fn reopen_lost(shared: Arc<Shared>) {
    let (panes, resume_sessions): (Vec<(PaneId, bool)>, bool) = {
        let reg = shared.registry();
        let resume_sessions = reg.settings().resume_sessions_on_start;
        let panes = reg
            .workspaces()
            .iter()
            .filter_map(|w| reg.panes_of(w.id).ok())
            .flatten()
            .filter(|p| p.status == PaneStatus::Lost)
            .map(|p| (p.id, p.cli == Cli::Shell || p.session_ref.is_none()))
            .filter(|&(_, sessionless)| sessionless || resume_sessions)
            .collect();
        (panes, resume_sessions)
    };
    tracing::info!(
        panes = panes.len(),
        resume_sessions,
        "relaunching the panes lost when plyd stopped"
    );
    for (pane_id, sessionless) in panes {
        match resume(&shared, pane_id).await {
            Ok(pane) if sessionless => {
                tracing::info!(pane_id, cli = ?pane.cli, "started a pane without a session afresh");
            }
            Ok(pane) => {
                tracing::info!(pane_id, cli = ?pane.cli, session = ?pane.session_ref, "resumed the pane's session at plyd's start");
            }
            Err(e) => {
                tracing::warn!(pane_id, error = %e.msg, "cannot relaunch the pane; it stays lost");
            }
        }
    }
}

/// Deletes `run/panes/<id>/` of a closed pane; a failure is only logged.
pub fn remove_pane_dir(pane_id: PaneId, dir: &Path) {
    match std::fs::remove_dir_all(dir) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => {
            tracing::warn!(pane_id, dir = %dir.display(), error = %e, "cannot remove the pane's run directory")
        }
    }
}

struct LaunchOptions<'a> {
    program: &'a Path,
    cwd: &'a Path,
    settings: &'a Settings,
    worktree: Option<&'a str>,
    resume: Option<&'a str>,
    attach: Option<&'a str>,
    prompt: Option<&'a str>,
}

/// The palette `theme.set` gave, waiting [`PALETTE_WAIT`] for one; `pane_id` is the pane being resumed, if any, for the log.
async fn wait_palette(shared: &Shared, pane_id: Option<PaneId>) -> MethodResult<Palette> {
    let mut rx = shared.palette.subscribe();
    let waited = tokio::time::timeout(PALETTE_WAIT, rx.wait_for(Option::is_some)).await;
    match waited {
        Ok(Ok(palette)) => palette
            .clone()
            .ok_or_else(|| refuse(ErrorCode::Internal, "the palette vanished")),
        Ok(Err(_)) | Err(_) => {
            tracing::warn!(
                ?pane_id,
                "a spawn waited {PALETTE_WAIT:?} for theme.set in vain"
            );
            Err(refuse(
                ErrorCode::InvalidState,
                "plyd has no terminal palette yet; send theme.set first",
            ))
        }
    }
}

fn agent_cli(cli: Cli) -> Option<AgentCli> {
    match cli {
        Cli::Claude => Some(AgentCli::Claude),
        Cli::Codex => Some(AgentCli::Codex),
        Cli::Shell => None,
    }
}

/// The program for `cli` from the login PATH once the shell has had its late probe ([`crate::login::Login::settled`]), version-checked, with the version when its install names one; `pane_id` is the pane being resumed, if any, for the log.
async fn resolve_program(
    shared: &Shared,
    pane_id: Option<PaneId>,
    cli: Cli,
) -> MethodResult<(PathBuf, Option<CliVersion>)> {
    let Some(agent) = agent_cli(cli) else {
        return Ok((shared.login.get().shell.clone(), None));
    };
    let name = ply_agents::cli_name(agent);
    let login = shared.login.settled().await;
    let Some(program) = login.which(name) else {
        tracing::warn!(
            ?pane_id,
            cli = name,
            from_shell = login.from_shell,
            "the CLI is not on the login shell's PATH"
        );
        let msg = if login.from_shell {
            format!("{name} is not on the login shell's PATH")
        } else {
            format!("{name} is not on plyd's PATH, and the login shell has not reported its own")
        };
        return Err(refuse(ErrorCode::CliNotFound, msg));
    };
    let adapter = adapter(agent);
    match adapter.installed_version(&program) {
        Ok(version) => {
            if let Err(e) = adapter.check_version(&version) {
                tracing::warn!(?pane_id, cli = name, %version, error = %e, "refusing a CLI below the supported minimum");
                return Err(refuse(ErrorCode::CliTooOld, e.to_string()));
            }
            tracing::debug!(?pane_id, cli = name, %version, "CLI version accepted");
            Ok((program, Some(version)))
        }
        Err(e) => {
            tracing::warn!(?pane_id, cli = name, program = %program.display(), error = %e, "CLI version unknown; launching anyway");
            Ok((program, None))
        }
    }
}

/// The version of `cli` a launch would run now, when the login PATH has it, its install names a version and that version is supported.
async fn installed_version(shared: &Shared, cli: AgentCli) -> Option<CliVersion> {
    let name = ply_agents::cli_name(cli);
    let program = shared.login.settled().await.which(name)?;
    let adapter = adapter(cli);
    match adapter.installed_version(&program) {
        Ok(version) => match adapter.check_version(&version) {
            Ok(()) => Some(version),
            Err(e) => {
                tracing::warn!(cli = name, %version, error = %e, "the installed CLI is below the supported minimum; no pane moves to it");
                None
            }
        },
        Err(e) => {
            tracing::debug!(cli = name, program = %program.display(), error = %e, "the installed CLI's version is unknown; no pane moves to it");
            None
        }
    }
}

fn default_title(cli: Cli, shell: &Path) -> String {
    match cli {
        Cli::Claude => "claude".to_owned(),
        Cli::Codex => "codex".to_owned(),
        Cli::Shell => shell
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("shell")
            .to_owned(),
    }
}

fn initial_status(cli: Cli) -> PaneStatus {
    match cli {
        Cli::Shell => PaneStatus::Idle,
        Cli::Claude | Cli::Codex => PaneStatus::Starting,
    }
}

fn build_launch(
    shared: &Shared,
    pane_id: PaneId,
    cli: Cli,
    o: &LaunchOptions<'_>,
) -> MethodResult<LaunchSpec> {
    let dir = shared.paths.pane_dir(pane_id);
    let (spec, files) = match agent_cli(cli) {
        None => (
            LaunchSpec {
                cli,
                argv: vec![o.program.display().to_string(), "-l".to_owned()],
                env: terminal_env(),
                cwd: o.cwd.display().to_string(),
                worktree: None,
                resume: None,
            },
            Vec::new(),
        ),
        Some(agent) => {
            let hook_socket = shared.paths.hook_socket();
            let status_line = match agent {
                AgentCli::Claude => user_status_line(pane_id, o.cwd, &shared.login.get().base),
                AgentCli::Codex => None,
            };
            let request = LaunchRequest {
                pane_id,
                program: o.program,
                cwd: o.cwd,
                hook_program: &shared.hook_program,
                hook_socket: &hook_socket,
                pane_dir: &dir,
                settings: o.settings,
                worktree: o.worktree,
                resume: o.resume,
                attach: o.attach,
                prompt: o.prompt,
                status_line: status_line.as_ref(),
            };
            let launch = adapter(agent).launch(&request).map_err(|e| match e {
                ply_agents::Error::InvalidLaunch(_) | ply_agents::Error::NonUtf8Path(_) => {
                    tracing::warn!(pane_id, error = %e, "launch request refused");
                    refuse(ErrorCode::BadRequest, e.to_string())
                }
                other => {
                    tracing::error!(pane_id, error = %other, "cannot build the launch spec");
                    refuse(ErrorCode::SpawnFailed, other.to_string())
                }
            })?;
            (launch.spec, launch.files)
        }
    };
    write_launch(shared, pane_id, spec, &files)
}

/// The environment a pane that is not an agent adds to the login one.
fn terminal_env() -> BTreeMap<String, String> {
    BTreeMap::from([
        ("TERM".to_owned(), ply_agents::TERM.to_owned()),
        ("COLORTERM".to_owned(), ply_agents::COLORTERM.to_owned()),
    ])
}

/// Writes `files` and `launch.json` into the pane's run directory (created mode 0700) and returns `spec`.
fn write_launch(
    shared: &Shared,
    pane_id: PaneId,
    spec: LaunchSpec,
    files: &[ply_agents::PaneFile],
) -> MethodResult<LaunchSpec> {
    let dir = shared.paths.pane_dir(pane_id);
    create_private_dir(&dir)
        .map_err(|e| internal_for(pane_id, "cannot create the pane directory", &e))?;
    for file in files {
        write_private(pane_id, &file.path, file.contents.as_bytes())?;
    }
    let json = spec.to_json().map_err(|e| {
        internal_for(
            pane_id,
            "cannot serialise launch.json",
            &crate::Error::Agents(e),
        )
    })?;
    write_private(pane_id, &dir.join(LAUNCH_FILE), json.as_bytes())?;
    Ok(spec)
}

/// Largest Claude Code settings file read for its `statusLine`.
const MAX_SETTINGS_BYTES: u64 = 1 << 20;

/// The user's own `statusLine` as Claude Code picks it without ply: the project's `settings.local.json`, its `settings.json`, then the user's.
fn user_status_line(pane_id: PaneId, cwd: &Path, env: &BTreeMap<String, String>) -> Option<Value> {
    let dir = |key: &str| env.get(key).filter(|v| !v.is_empty()).map(PathBuf::from);
    let user = dir("CLAUDE_CONFIG_DIR").or_else(|| dir("HOME").map(|h| h.join(".claude")));
    let project = cwd.join(".claude");
    [
        Some(project.join("settings.local.json")),
        Some(project.join("settings.json")),
        user.map(|d| d.join("settings.json")),
    ]
    .into_iter()
    .flatten()
    .find_map(|path| status_line_in(pane_id, &path))
}

/// The `statusLine` object of the settings file at `path`; `None` when it has none or cannot be read (logged).
fn status_line_in(pane_id: PaneId, path: &Path) -> Option<Value> {
    let file = match std::fs::File::open(path) {
        Ok(file) => file,
        Err(e) if e.kind() == ErrorKind::NotFound => return None,
        Err(e) => {
            tracing::warn!(pane_id, file = %path.display(), error = %e, "cannot open a Claude Code settings file for its statusLine");
            return None;
        }
    };
    let mut bytes = Vec::new();
    if let Err(e) = std::io::Read::read_to_end(
        &mut std::io::Read::take(file, MAX_SETTINGS_BYTES + 1),
        &mut bytes,
    ) {
        tracing::warn!(pane_id, file = %path.display(), error = %e, "cannot read a Claude Code settings file for its statusLine");
        return None;
    }
    if bytes.len() as u64 > MAX_SETTINGS_BYTES {
        tracing::warn!(pane_id, file = %path.display(), "a Claude Code settings file is too large to read for its statusLine");
        return None;
    }
    match serde_json::from_slice::<Value>(&bytes) {
        Ok(settings) => settings
            .get("statusLine")
            .filter(|s| s.is_object())
            .cloned(),
        Err(e) => {
            tracing::warn!(pane_id, file = %path.display(), error = %e, "a Claude Code settings file is not JSON; its statusLine is ignored");
            None
        }
    }
}

fn write_private(pane_id: PaneId, path: &Path, bytes: &[u8]) -> MethodResult<()> {
    std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)
        .and_then(|mut f| f.write_all(bytes))
        .map_err(|source| {
            internal_for(
                pane_id,
                "cannot write a pane file",
                &crate::Error::Io {
                    what: "cannot write",
                    path: path.to_path_buf(),
                    source,
                },
            )
        })
}

fn new_engine(
    pane_id: PaneId,
    g: Geometry,
    palette: &Palette,
    settings: &Settings,
) -> MethodResult<Engine> {
    let mut engine = Engine::new(pane_id, g.cols, g.rows, settings.scrollback_lines, palette)
        .map_err(|e| internal_for(pane_id, "cannot create the terminal", &e.into()))?;
    engine
        .resize(g.cols, g.rows, g.cell_width_px, g.cell_height_px)
        .map_err(|e| internal_for(pane_id, "cannot size the terminal", &e.into()))?;
    engine.set_option_as_meta(settings.option_as_meta);
    Ok(engine)
}

fn spawn(
    shared: &Shared,
    pane_id: PaneId,
    spec: &LaunchSpec,
    geometry: Geometry,
) -> MethodResult<Started> {
    let env = shared.login.get().env_for(&spec.env);
    let request = SpawnSpec {
        pane_id,
        argv: &spec.argv,
        env: &env,
        cwd: Path::new(&spec.cwd),
        geometry,
    };
    match spawn_pane(&request) {
        Ok((process, channels)) => Ok(Started {
            process,
            channels,
            adopted: None,
        }),
        Err(e) => {
            tracing::warn!(pane_id, error = %e, "cannot start the pane's process");
            Err(refuse(ErrorCode::SpawnFailed, e.to_string()))
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    struct Dir(PathBuf);

    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn write(path: &Path, text: &str) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    #[test]
    fn the_users_status_line_comes_from_the_project_first_then_their_own_settings() {
        let root =
            Dir(std::env::temp_dir().join(format!("ply-status-line-{}", std::process::id())));
        let home = root.0.join("home");
        let project = root.0.join("project");
        let env = BTreeMap::from([("HOME".to_owned(), home.display().to_string())]);
        let line =
            |cmd: &str| json!({"statusLine": {"type": "command", "command": cmd}}).to_string();
        assert_eq!(user_status_line(1, &project, &env), None);

        write(&home.join(".claude/settings.json"), &line("user"));
        assert_eq!(
            user_status_line(1, &project, &env).unwrap()["command"],
            "user"
        );
        write(&project.join(".claude/settings.json"), &line("project"));
        assert_eq!(
            user_status_line(1, &project, &env).unwrap()["command"],
            "project"
        );
        write(&project.join(".claude/settings.local.json"), &line("local"));
        assert_eq!(
            user_status_line(1, &project, &env).unwrap()["command"],
            "local"
        );

        write(&project.join(".claude/settings.local.json"), "{not json");
        write(
            &project.join(".claude/settings.json"),
            r#"{"statusLine": "text"}"#,
        );
        assert_eq!(
            user_status_line(1, &project, &env).unwrap()["command"],
            "user",
            "an unreadable file and a statusLine that is not an object are passed over"
        );

        let config = root.0.join("config");
        write(&config.join("settings.json"), &line("config dir"));
        let env = BTreeMap::from([
            ("HOME".to_owned(), home.display().to_string()),
            ("CLAUDE_CONFIG_DIR".to_owned(), config.display().to_string()),
        ]);
        assert_eq!(
            user_status_line(1, &project, &env).unwrap()["command"],
            "config dir"
        );
    }
}
