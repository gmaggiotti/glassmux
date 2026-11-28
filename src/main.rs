//! glassmux: the see-through terminal for coding agents.
//!
//! `glassmux` attaches to (or starts) a background server that owns all
//! terminals. Every other subcommand is a one-shot request to that server,
//! which makes glassmux scriptable by people and by agents alike.

mod client;
mod git;
mod hooks;
mod layout;
mod pane;
mod paths;
mod protocol;
mod render;
mod server;
mod store;
mod workspace;

use anyhow::{Result, bail};
use clap::{Parser, Subcommand};
use std::io::Read;

use protocol::{Request, Response, Status};

#[derive(Parser)]
#[command(
    name = "glassmux",
    version,
    about = "The see-through terminal for coding agents"
)]
struct Cli {
    #[command(subcommand)]
    command: Option<Cmd>,
}

#[derive(Subcommand)]
enum Cmd {
    /// Attach to the server (starting it if needed). Same as no subcommand.
    Attach,
    /// Open an agent workspace: a git worktree plus a tab running the agent.
    New {
        /// Workspace name, e.g. fix-login.
        name: String,
        /// Agent to run: claude, codex, shell, or any command.
        #[arg(short, long, default_value = "claude")]
        agent: String,
        /// Initial prompt for the agent.
        #[arg(short, long)]
        prompt: Option<String>,
        /// Run in the current directory instead of a new git worktree.
        #[arg(long)]
        no_worktree: bool,
    },
    /// Open a plain shell tab.
    Tab { name: String },
    /// List tabs and what their agents are doing.
    Ls {
        /// Machine-readable output.
        #[arg(long)]
        json: bool,
    },
    /// Print the visible text of a tab's focused pane.
    Capture { name: String },
    /// Type text into a tab's focused pane.
    SendKeys {
        name: String,
        text: String,
        /// Press Enter after the text.
        #[arg(short, long)]
        enter: bool,
    },
    /// Close a tab and remove its worktree (the branch is kept).
    Kill {
        name: String,
        /// Discard uncommitted changes in the worktree.
        #[arg(long)]
        force: bool,
        /// Leave the worktree on disk.
        #[arg(long)]
        keep_worktree: bool,
        /// Also delete the workspace's branch.
        #[arg(long)]
        delete_branch: bool,
    },
    /// Show the event history of a workspace.
    Log {
        name: String,
        #[arg(short, default_value_t = 30)]
        n: usize,
    },
    /// Report status from any agent or script: working, waiting, idle, exited.
    Report {
        status: String,
        message: Option<String>,
        /// Defaults to $GLASSMUX_WORKSPACE (set in every glassmux pane).
        #[arg(long)]
        workspace: Option<String>,
    },
    /// Stop the server and close every tab.
    KillServer,
    /// Run the server in the foreground (normally started automatically).
    #[command(hide = true)]
    Server,
    /// Receive a Claude Code hook event on stdin (installed automatically).
    #[command(hide = true)]
    Hook {
        #[arg(long)]
        workspace: Option<String>,
    },
}

fn main() {
    if let Err(e) = run() {
        eprintln!("glassmux: {e:#}");
        std::process::exit(1);
    }
}

fn cwd() -> Result<String> {
    Ok(std::env::current_dir()?.to_string_lossy().to_string())
}

/// Print a response; errors become a non-zero exit.
fn finish(resp: Response) -> Result<()> {
    match resp {
        Response::Ok(m) | Response::Text(m) => {
            if !m.is_empty() {
                println!("{m}");
            }
            Ok(())
        }
        Response::Err(e) => bail!(e),
        Response::Tabs(_) => Ok(()),
    }
}

fn run() -> Result<()> {
    let cli = Cli::parse();
    match cli.command.unwrap_or(Cmd::Attach) {
        Cmd::Attach => client::attach(),
        Cmd::Server => server::run(&paths::socket_path()?),
        Cmd::New {
            name,
            agent,
            prompt,
            no_worktree,
        } => finish(client::request_on(
            client::connect_or_start()?,
            Request::New {
                name,
                agent: Some(agent),
                cwd: cwd()?,
                worktree: !no_worktree,
                prompt,
            },
        )?),
        Cmd::Tab { name } => finish(client::request_on(
            client::connect_or_start()?,
            Request::New {
                name,
                agent: None,
                cwd: cwd()?,
                worktree: false,
                prompt: None,
            },
        )?),
        Cmd::Ls { json } => {
            let Ok(Response::Tabs(tabs)) = client::request(Request::List) else {
                println!("no glassmux server running; start one with: glassmux");
                return Ok(());
            };
            if json {
                println!("{}", serde_json::to_string_pretty(&tabs)?);
                return Ok(());
            }
            println!(
                "{:<3} {:<20} {:<10} {:<8} {:>5}  DETAIL",
                "#", "NAME", "STATUS", "AGENT", "AGE"
            );
            for t in tabs {
                let (status, agent, age, detail) = match &t.agent {
                    Some(a) => (
                        format!("{} {}", a.status.icon(), a.status.as_str()),
                        a.agent.clone(),
                        ago(a.updated_at),
                        hooks::one_line(&a.detail, 60),
                    ),
                    None => (
                        "  shell".into(),
                        "-".into(),
                        "-".into(),
                        format!("{} pane(s)", t.panes),
                    ),
                };
                let mark = if t.active { "*" } else { " " };
                println!(
                    "{:<3} {:<20} {:<10} {:<8} {:>5}  {}",
                    format!("{}{mark}", t.index + 1),
                    t.name,
                    status,
                    agent,
                    age,
                    detail
                );
            }
            Ok(())
        }
        Cmd::Capture { name } => finish(client::request(Request::Capture { name })?),
        Cmd::SendKeys { name, text, enter } => {
            finish(client::request(Request::SendKeys { name, text, enter })?)
        }
        Cmd::Kill {
            name,
            force,
            keep_worktree,
            delete_branch,
        } => finish(client::request(Request::Kill {
            name,
            force,
            delete_branch,
            keep_worktree,
        })?),
        Cmd::Log { name, n } => {
            let mut events = store::Store::open_default()?.events(&name, n)?;
            events.reverse();
            for e in events {
                println!("{:>5}  {:<16} {}", ago(e.ts), e.kind, e.detail);
            }
            Ok(())
        }
        Cmd::Report {
            status,
            message,
            workspace,
        } => {
            let Some(status) = Status::parse(&status) else {
                bail!("unknown status '{status}' (use working, waiting, idle or exited)")
            };
            let Some(workspace) = workspace.or_else(|| std::env::var("GLASSMUX_WORKSPACE").ok())
            else {
                bail!("not inside a glassmux pane (pass --workspace)")
            };
            finish(client::request(Request::Report {
                workspace,
                status,
                message: message.unwrap_or_default(),
            })?)
        }
        Cmd::KillServer => finish(client::request(Request::KillServer)?),
        Cmd::Hook { workspace } => {
            // Never fail or print: a broken hook must not disturb the agent.
            let _ = (|| -> Result<()> {
                let mut input = String::new();
                std::io::stdin().read_to_string(&mut input)?;
                let payload = serde_json::from_str(&input)?;
                let workspace = workspace
                    .or_else(|| std::env::var("GLASSMUX_WORKSPACE").ok())
                    .unwrap_or_default();
                client::request(Request::Hook { workspace, payload })?;
                Ok(())
            })();
            Ok(())
        }
    }
}

/// "5s", "3m", "2h", "4d".
fn ago(ts: i64) -> String {
    let d = (store::now() - ts).max(0);
    match d {
        0..=59 => format!("{d}s"),
        60..=3599 => format!("{}m", d / 60),
        3600..=86399 => format!("{}h", d / 3600),
        _ => format!("{}d", d / 86400),
    }
}
