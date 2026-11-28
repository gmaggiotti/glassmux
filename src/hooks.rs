//! Turning agent hook events into glassmux status, and wiring the hooks into
//! Claude Code's per-project settings.
//!
//! Claude Code runs `glassmux hook --workspace <name>` for each event and
//! passes the event as JSON on stdin. The hook must be fast, silent and never
//! fail: a broken hook must not get in the agent's way.

use anyhow::{Context, Result};
use serde_json::{Value, json};
use std::path::Path;

use crate::protocol::Status;

/// Claude Code hook events glassmux listens to.
pub const CLAUDE_EVENTS: &[&str] = &[
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "Notification",
    "Stop",
    "SubagentStop",
    "SessionEnd",
];

/// Tool events take a matcher; "*" matches every tool.
fn takes_matcher(event: &str) -> bool {
    matches!(event, "PreToolUse" | "PostToolUse")
}

/// What one hook event means for the workspace.
#[derive(Debug, PartialEq)]
pub struct Update {
    /// New status, or None to log the event without changing status.
    pub status: Option<Status>,
    pub kind: String,
    pub detail: String,
}

/// Interpret a Claude Code hook payload.
pub fn interpret(payload: &Value) -> Update {
    let kind = payload["hook_event_name"]
        .as_str()
        .unwrap_or("unknown")
        .to_string();
    let (status, detail) = match kind.as_str() {
        "SessionStart" => (Some(Status::Idle), "session started".to_string()),
        "UserPromptSubmit" => (
            Some(Status::Working),
            format!("prompt: {}", payload["prompt"].as_str().unwrap_or("")),
        ),
        "PreToolUse" => (Some(Status::Working), describe_tool(payload)),
        // PostToolUse is noisy; log it but keep the status from PreToolUse.
        "PostToolUse" => (None, format!("done: {}", describe_tool(payload))),
        "Notification" => (
            Some(Status::Waiting),
            payload["message"]
                .as_str()
                .unwrap_or("needs your attention")
                .to_string(),
        ),
        "Stop" => (Some(Status::Idle), "finished turn".to_string()),
        "SubagentStop" => (None, "subagent finished".to_string()),
        "SessionEnd" => (Some(Status::Exited), "session ended".to_string()),
        _ => (None, String::new()),
    };
    Update {
        status,
        kind,
        detail: one_line(&detail, 160),
    }
}

/// "Bash: cargo test", "Edit: src/main.rs", or just the tool name.
fn describe_tool(payload: &Value) -> String {
    let tool = payload["tool_name"].as_str().unwrap_or("tool");
    let input = &payload["tool_input"];
    let arg = [
        "command",
        "file_path",
        "path",
        "pattern",
        "url",
        "description",
    ]
    .iter()
    .find_map(|k| input[*k].as_str());
    match arg {
        Some(a) => format!("{tool}: {a}"),
        None => tool.to_string(),
    }
}

/// Collapse whitespace and cut to `max` characters.
pub fn one_line(s: &str, max: usize) -> String {
    let flat = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if flat.chars().count() <= max {
        flat
    } else {
        let cut: String = flat.chars().take(max.saturating_sub(1)).collect();
        format!("{cut}…")
    }
}

/// Add glassmux hooks to `<dir>/.claude/settings.local.json`, keeping any
/// settings and hooks already there. Safe to run repeatedly.
pub fn install_claude_hooks(dir: &Path, hook_command: &str) -> Result<()> {
    let claude_dir = dir.join(".claude");
    std::fs::create_dir_all(&claude_dir)?;
    let path = claude_dir.join("settings.local.json");

    let mut settings: Value = match std::fs::read_to_string(&path) {
        Ok(text) if !text.trim().is_empty() => serde_json::from_str(&text)
            .with_context(|| format!("{} is not valid JSON", path.display()))?,
        _ => json!({}),
    };
    merge_hooks(&mut settings, hook_command);
    std::fs::write(&path, serde_json::to_string_pretty(&settings)? + "\n")?;
    Ok(())
}

fn merge_hooks(settings: &mut Value, hook_command: &str) {
    if !settings.is_object() {
        *settings = json!({});
    }
    let hooks = settings
        .as_object_mut()
        .unwrap()
        .entry("hooks")
        .or_insert_with(|| json!({}));
    if !hooks.is_object() {
        *hooks = json!({});
    }
    let hooks = hooks.as_object_mut().unwrap();

    for event in CLAUDE_EVENTS {
        let list = hooks.entry(*event).or_insert_with(|| json!([]));
        if !list.is_array() {
            *list = json!([]);
        }
        let list = list.as_array_mut().unwrap();
        // Drop a previous glassmux entry (e.g. the binary moved) and re-add.
        list.retain(|group| !is_glassmux_group(group));
        let mut group = json!({ "hooks": [{ "type": "command", "command": hook_command }] });
        if takes_matcher(event) {
            group["matcher"] = json!("*");
        }
        list.push(group);
    }
}

fn is_glassmux_group(group: &Value) -> bool {
    group["hooks"].as_array().is_some_and(|hs| {
        hs.iter().any(|h| {
            h["command"]
                .as_str()
                .is_some_and(|c| c.contains("glassmux") && c.contains(" hook"))
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interprets_tool_and_notification_events() {
        let u = interpret(&json!({
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_input": { "command": "cargo   test\n --all" }
        }));
        assert_eq!(u.status, Some(Status::Working));
        assert_eq!(u.detail, "Bash: cargo test --all");

        let u = interpret(&json!({
            "hook_event_name": "Notification",
            "message": "Claude needs your permission to use Bash"
        }));
        assert_eq!(u.status, Some(Status::Waiting));

        let u = interpret(&json!({ "hook_event_name": "Stop" }));
        assert_eq!(u.status, Some(Status::Idle));

        let u = interpret(
            &json!({ "hook_event_name": "PostToolUse", "tool_name": "Edit",
                                   "tool_input": { "file_path": "src/a.rs" } }),
        );
        assert_eq!(u.status, None);
        assert_eq!(u.detail, "done: Edit: src/a.rs");
    }

    #[test]
    fn truncates_long_details() {
        let long = "x".repeat(500);
        assert_eq!(one_line(&long, 10).chars().count(), 10);
    }

    #[test]
    fn merge_keeps_user_hooks_and_is_idempotent() {
        let mut s = json!({
            "permissions": { "allow": ["Bash(ls)"] },
            "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "say done" }] }] }
        });
        merge_hooks(&mut s, "/bin/glassmux hook --workspace a");
        merge_hooks(&mut s, "/new/glassmux hook --workspace a");

        assert_eq!(s["permissions"]["allow"][0], "Bash(ls)");
        let stop = s["hooks"]["Stop"].as_array().unwrap();
        assert_eq!(
            stop.len(),
            2,
            "user hook kept, glassmux hook not duplicated"
        );
        assert_eq!(stop[0]["hooks"][0]["command"], "say done");
        assert_eq!(
            stop[1]["hooks"][0]["command"],
            "/new/glassmux hook --workspace a"
        );
        assert_eq!(s["hooks"]["PreToolUse"][0]["matcher"], "*");
        assert!(s["hooks"]["Stop"][1].get("matcher").is_none());
    }

    #[test]
    fn installs_into_settings_file() {
        let tmp = tempfile::tempdir().unwrap();
        install_claude_hooks(tmp.path(), "glassmux hook --workspace t").unwrap();
        let text = std::fs::read_to_string(tmp.path().join(".claude/settings.local.json")).unwrap();
        let v: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(v["hooks"].as_object().unwrap().len(), CLAUDE_EVENTS.len());
    }
}
