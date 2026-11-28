//! Agent workspaces: setting up (and tearing down) the directory an agent
//! works in — normally a fresh git worktree on its own branch — and the
//! command line its tab runs.

use anyhow::{Result, bail};
use std::path::{Path, PathBuf};

use crate::{git, hooks, paths};

/// The directory an agent tab runs in.
#[derive(Debug, Clone)]
pub struct Prepared {
    pub dir: PathBuf,
    /// Repository the worktree belongs to (None when not using a worktree).
    pub repo: Option<PathBuf>,
    pub branch: Option<String>,
}

pub fn validate_name(name: &str) -> Result<()> {
    let ok = !name.is_empty()
        && name.len() <= 40
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        && !name.starts_with('-');
    if !ok {
        bail!("names use letters, digits, '-' and '_' (max 40), e.g. fix-login");
    }
    Ok(())
}

/// Absolute path of the running glassmux binary, shell-quoted.
pub fn exe() -> String {
    std::env::current_exe()
        .map(|p| shell_quote(&p.to_string_lossy()))
        .unwrap_or_else(|_| "glassmux".to_string())
}

/// Create the worktree (when asked and `from` is inside a repo) and wire up
/// status hooks for Claude Code.
pub fn prepare(name: &str, agent: &str, from: &Path, worktree: bool) -> Result<Prepared> {
    let repo = git::repo_root(from);
    let prepared = match (repo, worktree) {
        (Some(repo), true) => {
            let repo_name = repo
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default();
            let dest = paths::worktrees_dir()?.join(repo_name).join(name);
            if dest.exists() {
                bail!(
                    "{} already exists; remove it or pick another name",
                    dest.display()
                );
            }
            let branch = format!("glassmux/{name}");
            git::add_worktree(&repo, &dest, &branch)?;
            Prepared {
                dir: dest,
                repo: Some(repo),
                branch: Some(branch),
            }
        }
        _ => Prepared {
            dir: from.to_path_buf(),
            repo: None,
            branch: None,
        },
    };

    if agent == "claude" {
        let hook = format!("{} hook --workspace {name}", exe());
        hooks::install_claude_hooks(&prepared.dir, &hook)?;
        if git::repo_root(&prepared.dir).is_some() {
            git::exclude(&prepared.dir, ".claude/settings.local.json")?;
        }
    }
    Ok(prepared)
}

/// Command line for an agent tab. When the agent exits, glassmux records it
/// and leaves a shell open so you can look around.
pub fn agent_command(agent: &str, prompt: Option<&str>) -> String {
    let base = match agent {
        "shell" => "\"${SHELL:-sh}\"".to_string(),
        other => other.to_string(),
    };
    let agent_cmd = match prompt {
        Some(p) if agent != "shell" => format!("{base} {}", shell_quote(p)),
        _ => base,
    };
    format!(
        "{agent_cmd}; {exe} report exited 'agent exited' >/dev/null 2>&1; exec \"${{SHELL:-sh}}\"",
        exe = exe()
    )
}

pub struct Cleanup {
    pub force: bool,
    pub keep_worktree: bool,
    pub delete_branch: bool,
}

/// Remove a workspace's worktree. The branch is kept unless asked, so an
/// agent's commits are never lost by accident. Returns notes for the user.
pub fn cleanup(p: &Prepared, opts: &Cleanup) -> Result<Vec<String>> {
    let mut notes = vec![];
    let Some(repo) = &p.repo else {
        return Ok(notes);
    };
    if opts.keep_worktree {
        notes.push(format!("kept worktree {}", p.dir.display()));
        return Ok(notes);
    }
    if p.dir.exists() {
        if !opts.force
            && let Some(dirty) = git::dirty_summary(&p.dir)
        {
            bail!("worktree has uncommitted work ({dirty}); commit it, or use --force to discard");
        }
        git::remove_worktree(repo, &p.dir, opts.force)?;
        notes.push(format!("removed worktree {}", p.dir.display()));
    }
    if let Some(branch) = &p.branch {
        if opts.delete_branch {
            git::delete_branch(repo, branch)?;
            notes.push(format!("deleted branch {branch}"));
        } else {
            notes.push(format!("kept branch {branch}"));
        }
    }
    Ok(notes)
}

/// Quote a value for a POSIX shell command line.
pub fn shell_quote(s: &str) -> String {
    if !s.is_empty()
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_./=:@,+".contains(c))
    {
        s.to_string()
    } else {
        format!("'{}'", s.replace('\'', r"'\''"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_names() {
        assert!(validate_name("fix-login_2").is_ok());
        for bad in ["", "has space", "-flag", "a/b"] {
            assert!(validate_name(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn agent_command_quotes_prompt_and_reports_exit() {
        let c = agent_command("claude", Some("fix the 'login' bug"));
        assert!(c.starts_with("claude 'fix the '\\''login'\\'' bug'"));
        assert!(c.contains("report exited"));
        assert!(!agent_command("shell", Some("ignored")).contains("ignored"));
    }

    #[test]
    fn quotes_only_when_needed() {
        assert_eq!(shell_quote("/usr/bin/glassmux"), "/usr/bin/glassmux");
        assert_eq!(shell_quote("a b"), "'a b'");
        assert_eq!(shell_quote(""), "''");
    }

    #[test]
    fn prepare_without_repo_uses_dir() {
        let tmp = tempfile::tempdir().unwrap();
        let p = prepare("t", "codex", tmp.path(), true).unwrap();
        assert_eq!(p.dir, tmp.path());
        assert!(p.branch.is_none());
    }
}
