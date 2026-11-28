//! End-to-end tests: drive a real glassmux server through the CLI, with no
//! terminal attached. Each test gets its own GLASSMUX_HOME (and therefore its
//! own socket), so tests run in parallel without interfering.
//!
//! If you're an agent changing server behavior: add a test here. It's the
//! fastest way to prove a change works without a human at a terminal.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, Instant};

struct Harness {
    home: tempfile::TempDir,
    cwd: PathBuf,
}

impl Harness {
    fn new() -> Harness {
        let home = tempfile::tempdir().unwrap();
        let cwd = home.path().join("work");
        std::fs::create_dir_all(&cwd).unwrap();
        Harness { home, cwd }
    }

    fn cmd(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_glassmux"))
            .args(args)
            .current_dir(&self.cwd)
            .env("GLASSMUX_HOME", self.home.path())
            .env_remove("GLASSMUX_SOCKET")
            .env_remove("GLASSMUX_WORKSPACE")
            .env("SHELL", "/bin/sh")
            .output()
            .unwrap()
    }

    /// Run a command that must succeed; return its stdout.
    fn ok(&self, args: &[&str]) -> String {
        let out = self.cmd(args);
        assert!(
            out.status.success(),
            "glassmux {args:?} failed:\n{}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout).to_string()
    }

    /// Poll `capture` until the pane shows `needle` (output is asynchronous).
    fn wait_for(&self, tab: &str, needle: &str) -> String {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let screen = self.ok(&["capture", tab]);
            if screen.contains(needle) {
                return screen;
            }
            assert!(
                Instant::now() < deadline,
                "timed out waiting for {needle:?}; screen:\n{screen}"
            );
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn git_repo(&self) {
        let run = |args: &[&str]| {
            let st = Command::new("git")
                .args(args)
                .current_dir(&self.cwd)
                .output()
                .unwrap();
            assert!(
                st.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&st.stderr)
            );
        };
        run(&["init", "-q"]);
        run(&["config", "user.email", "t@example.com"]);
        run(&["config", "user.name", "t"]);
        std::fs::write(self.cwd.join("README"), "hi\n").unwrap();
        run(&["add", "."]);
        run(&["commit", "-qm", "init"]);
    }

    fn worktree(&self, name: &str) -> PathBuf {
        let repo = self.cwd.file_name().unwrap();
        self.home.path().join("worktrees").join(repo).join(name)
    }
}

impl Drop for Harness {
    fn drop(&mut self) {
        let _ = self.cmd(&["kill-server"]);
    }
}

fn ls_json(h: &Harness) -> serde_json::Value {
    serde_json::from_str(&h.ok(&["ls", "--json"])).unwrap()
}

#[test]
fn tab_send_keys_and_capture() {
    let h = Harness::new();
    h.ok(&["tab", "main"]);
    h.ok(&["send-keys", "main", "echo hello-$((40+2))", "--enter"]);
    h.wait_for("main", "hello-42");
}

#[test]
fn agent_workspace_gets_worktree_and_status() {
    let h = Harness::new();
    h.git_repo();
    // A stand-in agent that reports status the way any agent can.
    let agent = format!(
        "{} report waiting 'need a decision'; sleep 30",
        env!("CARGO_BIN_EXE_glassmux")
    );
    let out = h.ok(&["new", "fix-login", "--agent", &agent]);
    assert!(out.contains("branch: glassmux/fix-login"), "{out}");
    assert!(h.worktree("fix-login").join("README").exists());

    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let tabs = ls_json(&h);
        let agent = &tabs[0]["agent"];
        if agent["status"] == "Waiting" {
            assert_eq!(agent["detail"], "need a decision");
            break;
        }
        assert!(
            Instant::now() < deadline,
            "status never became Waiting: {tabs}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn kill_refuses_dirty_worktree_and_keeps_branch() {
    let h = Harness::new();
    h.git_repo();
    h.ok(&["new", "wip", "--agent", "shell"]);
    std::fs::write(h.worktree("wip").join("new.txt"), "x").unwrap();

    let refused = h.cmd(&["kill", "wip"]);
    assert!(!refused.status.success());
    assert!(String::from_utf8_lossy(&refused.stderr).contains("uncommitted"));

    let out = h.ok(&["kill", "wip", "--force"]);
    assert!(out.contains("kept branch glassmux/wip"), "{out}");
    assert!(!h.worktree("wip").exists());
}

#[test]
fn hook_events_update_status() {
    let h = Harness::new();
    h.ok(&["new", "hooked", "--agent", "shell", "--no-worktree"]);
    let send = |json: &str| {
        use std::io::Write;
        let mut child = Command::new(env!("CARGO_BIN_EXE_glassmux"))
            .args(["hook", "--workspace", "hooked"])
            .env("GLASSMUX_HOME", h.home.path())
            .stdin(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(json.as_bytes())
            .unwrap();
        assert!(child.wait().unwrap().success());
    };
    send(
        r#"{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"cargo test"}}"#,
    );
    let tabs = ls_json(&h);
    assert_eq!(tabs[0]["agent"]["status"], "Working");
    assert_eq!(tabs[0]["agent"]["detail"], "Bash: cargo test");

    send(r#"{"hook_event_name":"Stop"}"#);
    assert_eq!(ls_json(&h)[0]["agent"]["status"], "Idle");
    assert!(h.ok(&["log", "hooked"]).contains("PreToolUse"));
}

#[test]
fn closing_last_tab_stops_server() {
    let h = Harness::new();
    h.ok(&["tab", "only"]);
    h.ok(&["kill", "only"]);
    let deadline = Instant::now() + Duration::from_secs(3);
    while Path::new(&h.home.path().join("server.sock")).exists() {
        assert!(Instant::now() < deadline, "server did not exit");
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(h.ok(&["ls"]).contains("no glassmux server running"));
}
