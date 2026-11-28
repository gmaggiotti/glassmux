//! Messages between the glassmux server and its clients.
//!
//! Every message is a 4-byte big-endian length followed by that many bytes of
//! JSON. The same socket carries two kinds of conversation:
//!
//! * an **attached client** (the interactive UI) sends `Attach`, then `Input`
//!   and `Resize`; the server pushes `Frame`s until it sends `Detached`/`Exit`;
//! * a **one-shot request** (CLI commands, hooks, agents) sends one `Request`
//!   and reads one `Response`.

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::io::{ErrorKind, Read, Write};

/// Refuse absurd lengths so a corrupt stream can't make us allocate gigabytes.
const MAX_MESSAGE: usize = 64 * 1024 * 1024;

pub fn write_msg<W: Write, T: Serialize>(w: &mut W, msg: &T) -> Result<()> {
    let body = serde_json::to_vec(msg)?;
    w.write_all(&(body.len() as u32).to_be_bytes())?;
    w.write_all(&body)?;
    w.flush()?;
    Ok(())
}

/// Read one message. `Ok(None)` means the peer closed the connection cleanly.
pub fn read_msg<R: Read, T: DeserializeOwned>(r: &mut R) -> Result<Option<T>> {
    let mut len = [0u8; 4];
    match r.read_exact(&mut len) {
        Ok(()) => {}
        Err(e) if e.kind() == ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e.into()),
    }
    let len = u32::from_be_bytes(len) as usize;
    if len > MAX_MESSAGE {
        bail!("message too large ({len} bytes)");
    }
    let mut body = vec![0u8; len];
    r.read_exact(&mut body)?;
    Ok(Some(serde_json::from_slice(&body)?))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum ClientMsg {
    /// Become an interactive client. `cwd` is where new tabs start.
    Attach {
        cols: u16,
        rows: u16,
        cwd: String,
    },
    Resize {
        cols: u16,
        rows: u16,
    },
    /// Raw bytes typed by the user.
    Input(Vec<u8>),
    /// A one-shot command; the server answers with `ServerMsg::Response`.
    Request(Request),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum ServerMsg {
    Frame(Box<Frame>),
    /// This client was detached (by the user or another command).
    Detached,
    /// The server is shutting down (last pane closed or kill-server).
    Exit,
    Response(Response),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Request {
    Ping,
    /// List tabs.
    List,
    /// Open a tab. With `agent` set this is an agent workspace (own worktree,
    /// status tracking); without it, a plain shell tab.
    New {
        name: String,
        agent: Option<String>,
        cwd: String,
        worktree: bool,
        prompt: Option<String>,
    },
    /// Close a tab and clean up its worktree.
    Kill {
        name: String,
        force: bool,
        delete_branch: bool,
        keep_worktree: bool,
    },
    /// Type text into a tab's focused pane.
    SendKeys {
        name: String,
        text: String,
        enter: bool,
    },
    /// Visible text of a tab's focused pane.
    Capture {
        name: String,
    },
    /// A Claude Code hook event (JSON payload as received on stdin).
    Hook {
        workspace: String,
        payload: serde_json::Value,
    },
    /// Status reported by any agent or script.
    Report {
        workspace: String,
        status: Status,
        message: String,
    },
    KillServer,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Response {
    Ok(String),
    Err(String),
    Tabs(Vec<TabInfo>),
    Text(String),
}

/// What an agent is doing right now, as far as glassmux can tell.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Status {
    Starting,
    Working,
    Waiting,
    Idle,
    Exited,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Starting => "starting",
            Status::Working => "working",
            Status::Waiting => "waiting",
            Status::Idle => "idle",
            Status::Exited => "exited",
        }
    }

    pub fn parse(s: &str) -> Option<Status> {
        Some(match s {
            "starting" => Status::Starting,
            "working" => Status::Working,
            "waiting" => Status::Waiting,
            "idle" | "done" => Status::Idle,
            "exited" => Status::Exited,
            _ => return None,
        })
    }

    pub fn icon(self) -> &'static str {
        match self {
            Status::Starting => "○",
            Status::Working => "●",
            Status::Waiting => "◆",
            Status::Idle => "✓",
            Status::Exited => "✗",
        }
    }
}

/// Summary of a tab, used by the sidebar and `glassmux ls`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TabInfo {
    pub index: usize,
    pub name: String,
    pub panes: usize,
    pub active: bool,
    /// Present for agent workspaces.
    pub agent: Option<AgentInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentInfo {
    pub agent: String,
    pub status: Status,
    pub detail: String,
    pub dir: String,
    pub branch: Option<String>,
    pub updated_at: i64,
}

/// Everything an attached client needs to draw one screen. The server does
/// the layout; the client only paints.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Frame {
    pub cols: u16,
    pub rows: u16,
    pub tabs: Vec<TabInfo>,
    /// Width of the sidebar (0 when hidden).
    pub sidebar: u16,
    pub panes: Vec<PaneView>,
    /// Cursor position in screen coordinates, if it should be shown.
    pub cursor: Option<(u16, u16)>,
    pub mode: Mode,
    /// Transient message for the status line.
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum Mode {
    Normal,
    /// The prefix key was pressed; the next key is a command.
    Prefix,
    /// Typing into a status-line prompt.
    Prompt {
        label: String,
        input: String,
    },
    Help,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Rect {
    pub x: u16,
    pub y: u16,
    pub w: u16,
    pub h: u16,
}

impl Rect {
    pub fn right(&self) -> u16 {
        self.x + self.w
    }
    pub fn bottom(&self) -> u16 {
        self.y + self.h
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PaneView {
    pub id: u32,
    pub title: String,
    pub focused: bool,
    /// Title row is `area.y`; terminal content fills the rows below it.
    pub area: Rect,
    /// One entry per content row: runs of identically styled text.
    pub lines: Vec<Vec<Run>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Run {
    pub text: String,
    pub fg: Color,
    pub bg: Color,
    /// Bit set of the `BOLD`.. `INVERSE` flags below.
    pub flags: u8,
}

pub const BOLD: u8 = 1;
pub const DIM: u8 = 2;
pub const ITALIC: u8 = 4;
pub const UNDERLINE: u8 = 8;
pub const INVERSE: u8 = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Color {
    Default,
    Idx(u8),
    Rgb(u8, u8, u8),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_messages() {
        let mut buf = Vec::new();
        write_msg(&mut buf, &ClientMsg::Input(b"ls\r".to_vec())).unwrap();
        write_msg(&mut buf, &ClientMsg::Request(Request::Ping)).unwrap();
        let mut r = &buf[..];
        assert!(
            matches!(read_msg::<_, ClientMsg>(&mut r).unwrap(), Some(ClientMsg::Input(b)) if b == b"ls\r")
        );
        assert!(matches!(
            read_msg::<_, ClientMsg>(&mut r).unwrap(),
            Some(ClientMsg::Request(Request::Ping))
        ));
        assert!(read_msg::<_, ClientMsg>(&mut r).unwrap().is_none());
    }

    #[test]
    fn rejects_oversized_messages() {
        let bytes = (u32::MAX).to_be_bytes();
        assert!(read_msg::<_, ClientMsg>(&mut &bytes[..]).is_err());
    }
}
