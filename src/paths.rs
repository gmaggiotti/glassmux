//! Where glassmux keeps its state on disk.

use anyhow::{Context, Result};
use std::path::PathBuf;

/// Root directory for glassmux state. Override with `GLASSMUX_HOME`.
pub fn home() -> Result<PathBuf> {
    let dir = match std::env::var_os("GLASSMUX_HOME") {
        Some(p) => PathBuf::from(p),
        None => dirs::home_dir()
            .context("could not find your home directory")?
            .join(".glassmux"),
    };
    std::fs::create_dir_all(&dir).with_context(|| format!("creating {}", dir.display()))?;
    Ok(dir)
}

pub fn db_path() -> Result<PathBuf> {
    Ok(home()?.join("state.db"))
}

/// The server's Unix socket. Override with `GLASSMUX_SOCKET`.
pub fn socket_path() -> Result<PathBuf> {
    match std::env::var_os("GLASSMUX_SOCKET") {
        Some(p) if !p.is_empty() => Ok(PathBuf::from(p)),
        _ => Ok(home()?.join("server.sock")),
    }
}

/// Worktrees live under `<home>/worktrees/<repo-name>/<workspace>`.
pub fn worktrees_dir() -> Result<PathBuf> {
    let dir = home()?.join("worktrees");
    std::fs::create_dir_all(&dir)?;
    Ok(dir)
}
