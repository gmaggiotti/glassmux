//! Git worktree helpers: every workspace gets its own checkout and branch so
//! parallel agents never edit the same files.

use anyhow::{Context, Result, bail};
use std::path::{Path, PathBuf};
use std::process::Command;

fn git(dir: &Path, args: &[&str]) -> Result<String> {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .output()
        .context("could not run git")?;
    if !out.status.success() {
        bail!(
            "git {} failed: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

/// Top-level directory of the repository containing `dir`, if any.
pub fn repo_root(dir: &Path) -> Option<PathBuf> {
    git(dir, &["rev-parse", "--show-toplevel"])
        .ok()
        .map(PathBuf::from)
}

pub fn has_commits(repo: &Path) -> bool {
    git(repo, &["rev-parse", "--verify", "HEAD"]).is_ok()
}

pub fn branch_exists(repo: &Path, branch: &str) -> bool {
    git(
        repo,
        &[
            "rev-parse",
            "--verify",
            "--quiet",
            &format!("refs/heads/{branch}"),
        ],
    )
    .is_ok()
}

/// Create `<dest>` as a worktree on `branch`: a new branch from HEAD, or the
/// existing branch if there is one (so a closed workspace can be resumed).
pub fn add_worktree(repo: &Path, dest: &Path, branch: &str) -> Result<()> {
    if !has_commits(repo) {
        bail!(
            "{} has no commits yet; make a first commit or use --no-worktree",
            repo.display()
        );
    }
    if let Some(parent) = dest.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let dest_s = dest.to_string_lossy();
    // Forget worktrees whose directories were deleted by hand.
    let _ = git(repo, &["worktree", "prune"]);
    if branch_exists(repo, branch) {
        git(repo, &["worktree", "add", &dest_s, branch])?;
    } else {
        git(repo, &["worktree", "add", "-b", branch, &dest_s, "HEAD"])?;
    }
    Ok(())
}

/// Remove a worktree. Uncommitted changes make git refuse unless `force`.
pub fn remove_worktree(repo: &Path, dest: &Path, force: bool) -> Result<()> {
    let dest_s = dest.to_string_lossy();
    let mut args = vec!["worktree", "remove"];
    if force {
        args.push("--force");
    }
    args.push(&dest_s);
    git(repo, &args)?;
    Ok(())
}

pub fn delete_branch(repo: &Path, branch: &str) -> Result<()> {
    git(repo, &["branch", "-D", branch]).map(|_| ())
}

/// Add `pattern` to the repository's local exclude file (shared by all
/// worktrees), so files glassmux writes don't show up as changes.
pub fn exclude(dir: &Path, pattern: &str) -> Result<()> {
    let rel = git(dir, &["rev-parse", "--git-common-dir"])?;
    let common = if Path::new(&rel).is_absolute() {
        PathBuf::from(rel)
    } else {
        dir.join(rel)
    };
    let path = common.join("info").join("exclude");
    let existing = std::fs::read_to_string(&path).unwrap_or_default();
    if existing.lines().any(|l| l.trim() == pattern) {
        return Ok(());
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let sep = if existing.is_empty() || existing.ends_with('\n') {
        ""
    } else {
        "\n"
    };
    std::fs::write(&path, format!("{existing}{sep}{pattern}\n"))?;
    Ok(())
}

/// One-line summary of uncommitted changes, e.g. "3 files changed".
pub fn dirty_summary(dir: &Path) -> Option<String> {
    let out = git(dir, &["status", "--porcelain"]).ok()?;
    let n = out.lines().filter(|l| !l.is_empty()).count();
    (n > 0).then(|| format!("{n} file{} changed", if n == 1 { "" } else { "s" }))
}
