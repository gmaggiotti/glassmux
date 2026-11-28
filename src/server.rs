//! The glassmux server: owns every pane and tab, accepts clients on a Unix
//! socket, interprets keystrokes, and pushes frames to attached clients.
//!
//! Concurrency model: one thread per pane (reads PTY output), one per client
//! connection (reads messages), and one main loop that owns all state. The
//! threads only send `Event`s over a channel, so state needs no locks.

use anyhow::{Context, Result, bail};
use std::collections::HashMap;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant};

use crate::hooks;
use crate::layout::{self, Direction, Node, PaneId, Split};
use crate::pane::{Pane, Spawn};
use crate::protocol::*;
use crate::store::{Store, now};
use crate::workspace::{self, Cleanup, Prepared};

/// The prefix key: Ctrl-g. Chosen so it doesn't clash with tmux (Ctrl-b) or
/// readline (Ctrl-a) when glassmux runs inside them.
pub const PREFIX: u8 = 0x07;
const FRAME_INTERVAL: Duration = Duration::from_millis(16);
const MESSAGE_TTL: Duration = Duration::from_secs(4);

pub type ClientId = u64;

pub enum Event {
    PaneOutput(PaneId, Vec<u8>),
    PaneExited(PaneId),
    Connected(ClientId, UnixStream),
    Message(ClientId, ClientMsg),
    Disconnected(ClientId),
}

struct Agent {
    agent: String,
    status: Status,
    detail: String,
    workdir: Prepared,
    updated_at: i64,
}

struct Tab {
    name: String,
    root: Node,
    focused: PaneId,
    zoomed: bool,
    /// Directory new panes in this tab start in.
    cwd: String,
    agent: Option<Agent>,
}

struct Client {
    stream: UnixStream,
    attached: bool,
    mode: Mode,
}

pub struct Server {
    events: Sender<Event>,
    socket: PathBuf,
    panes: HashMap<PaneId, Pane>,
    tabs: Vec<Tab>,
    active: usize,
    clients: HashMap<ClientId, Client>,
    /// Screen size (cols, rows) of the most recently attached/resized client.
    size: (u16, u16),
    next_pane: PaneId,
    message: Option<(String, Instant)>,
    default_cwd: String,
    store: Option<Store>,
    dirty: bool,
    running: bool,
}

/// Bind the socket and run until the last pane closes or `kill-server`.
pub fn run(socket: &Path) -> Result<()> {
    if socket.exists() {
        if UnixStream::connect(socket).is_ok() {
            bail!(
                "a glassmux server is already running on {}",
                socket.display()
            );
        }
        std::fs::remove_file(socket)?; // stale socket from a crash
    }
    let listener =
        UnixListener::bind(socket).with_context(|| format!("binding {}", socket.display()))?;
    let (tx, rx) = mpsc::channel();
    spawn_acceptor(listener, tx.clone());

    let mut server = Server {
        events: tx,
        socket: socket.to_path_buf(),
        panes: HashMap::new(),
        tabs: vec![],
        active: 0,
        clients: HashMap::new(),
        size: (80, 24),
        next_pane: 1,
        message: None,
        default_cwd: std::env::current_dir()
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_else(|_| "/".into()),
        store: Store::open_default().ok(),
        dirty: false,
        running: true,
    };
    server.event_loop(rx);

    for c in server.clients.values_mut() {
        let _ = write_msg(&mut c.stream, &ServerMsg::Exit);
    }
    let _ = std::fs::remove_file(socket);
    Ok(())
}

fn spawn_acceptor(listener: UnixListener, tx: Sender<Event>) {
    std::thread::spawn(move || {
        for (id, stream) in (1 as ClientId..).zip(listener.incoming().flatten()) {
            let Ok(write_half) = stream.try_clone() else {
                continue;
            };
            if tx.send(Event::Connected(id, write_half)).is_err() {
                return;
            }
            let tx = tx.clone();
            std::thread::spawn(move || {
                let mut stream = stream;
                while let Ok(Some(msg)) = read_msg::<_, ClientMsg>(&mut stream) {
                    if tx.send(Event::Message(id, msg)).is_err() {
                        return;
                    }
                }
                let _ = tx.send(Event::Disconnected(id));
            });
        }
    });
}

impl Server {
    fn event_loop(&mut self, rx: Receiver<Event>) {
        let mut last_frame = Instant::now() - FRAME_INTERVAL;
        while self.running {
            match rx.recv_timeout(FRAME_INTERVAL) {
                Ok(ev) => {
                    self.handle(ev);
                    // Drain whatever else is queued before drawing.
                    while let Ok(ev) = rx.try_recv() {
                        self.handle(ev);
                        if !self.running {
                            break;
                        }
                    }
                }
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => break,
            }
            if let Some((_, at)) = &self.message
                && at.elapsed() > MESSAGE_TTL
            {
                self.message = None;
                self.dirty = true;
            }
            if self.dirty && last_frame.elapsed() >= FRAME_INTERVAL {
                self.broadcast();
                last_frame = Instant::now();
            }
        }
    }

    fn handle(&mut self, ev: Event) {
        match ev {
            Event::PaneOutput(id, bytes) => {
                if let Some(p) = self.panes.get_mut(&id) {
                    let reply = p.process(&bytes);
                    if !reply.is_empty() {
                        p.write_input(&reply);
                    }
                    self.dirty = true;
                }
            }
            Event::PaneExited(id) => self.remove_pane(id),
            Event::Connected(id, stream) => {
                self.clients.insert(
                    id,
                    Client {
                        stream,
                        attached: false,
                        mode: Mode::Normal,
                    },
                );
            }
            Event::Disconnected(id) => {
                self.clients.remove(&id);
            }
            Event::Message(id, msg) => self.on_message(id, msg),
        }
    }

    fn on_message(&mut self, cid: ClientId, msg: ClientMsg) {
        match msg {
            ClientMsg::Attach { cols, rows, cwd } => {
                if let Some(c) = self.clients.get_mut(&cid) {
                    c.attached = true;
                }
                self.size = (cols, rows);
                if self.tabs.is_empty() {
                    self.default_cwd = cwd.clone();
                    if let Err(e) = self.new_tab("shell", None, &cwd, None) {
                        self.flash(format!("{e:#}"));
                    }
                }
                self.relayout();
            }
            ClientMsg::Resize { cols, rows } => {
                self.size = (cols, rows);
                self.relayout();
            }
            ClientMsg::Input(bytes) => self.on_input(cid, &bytes),
            ClientMsg::Request(req) => {
                let resp = self.on_request(req);
                if let Some(c) = self.clients.get_mut(&cid) {
                    let _ = write_msg(&mut c.stream, &ServerMsg::Response(resp));
                }
            }
        }
    }

    // ---------------------------------------------------------------- input

    fn on_input(&mut self, cid: ClientId, bytes: &[u8]) {
        let mut forward: Vec<u8> = vec![];
        let mut i = 0;
        while i < bytes.len() {
            let b = bytes[i];
            let mode = self
                .clients
                .get(&cid)
                .map(|c| c.mode.clone())
                .unwrap_or(Mode::Normal);
            match mode {
                Mode::Normal => {
                    if b == PREFIX {
                        self.send_to_focused(&std::mem::take(&mut forward));
                        self.set_mode(cid, Mode::Prefix);
                    } else {
                        forward.push(b);
                    }
                }
                Mode::Prefix => {
                    self.set_mode(cid, Mode::Normal);
                    // Arrow keys arrive as ESC [ A..D.
                    if b == 0x1b && bytes.get(i + 1) == Some(&b'[') {
                        if let Some(&k) = bytes.get(i + 2) {
                            i += 2;
                            let dir = match k {
                                b'A' => Some(Direction::Up),
                                b'B' => Some(Direction::Down),
                                b'C' => Some(Direction::Right),
                                b'D' => Some(Direction::Left),
                                _ => None,
                            };
                            if let Some(d) = dir {
                                self.focus_dir(d);
                            }
                        }
                    } else {
                        self.prefix_command(cid, b);
                    }
                }
                Mode::Prompt { label, mut input } => match b {
                    b'\r' | b'\n' => {
                        self.set_mode(cid, Mode::Normal);
                        self.submit_prompt(&input);
                    }
                    0x1b | 0x03 => self.set_mode(cid, Mode::Normal),
                    0x7f | 0x08 => {
                        input.pop();
                        self.set_mode(cid, Mode::Prompt { label, input });
                    }
                    0x20..=0x7e => {
                        input.push(b as char);
                        self.set_mode(cid, Mode::Prompt { label, input });
                    }
                    _ => {}
                },
                Mode::Help => self.set_mode(cid, Mode::Normal),
            }
            i += 1;
        }
        self.send_to_focused(&forward);
    }

    fn set_mode(&mut self, cid: ClientId, mode: Mode) {
        if let Some(c) = self.clients.get_mut(&cid) {
            c.mode = mode;
        }
        self.dirty = true;
    }

    fn prefix_command(&mut self, cid: ClientId, key: u8) {
        match key {
            PREFIX => self.send_to_focused(&[PREFIX]),
            b'c' => {
                let name = self.unique_name("shell");
                let cwd = self.current_cwd();
                if let Err(e) = self.new_tab(&name, None, &cwd, None) {
                    self.flash(format!("{e:#}"));
                }
            }
            b'a' => self.set_mode(
                cid,
                Mode::Prompt {
                    label: "new agent workspace: <name> [agent] [prompt…]".into(),
                    input: String::new(),
                },
            ),
            b'n' => self.select_tab((self.active + 1) % self.tabs.len().max(1)),
            b'p' => {
                self.select_tab((self.active + self.tabs.len().max(1) - 1) % self.tabs.len().max(1))
            }
            b'1'..=b'9' => self.select_tab((key - b'1') as usize),
            b'|' | b'%' | b's' => self.split(Split::Right),
            b'-' | b'"' | b'v' => self.split(Split::Down),
            b'h' => self.focus_dir(Direction::Left),
            b'j' => self.focus_dir(Direction::Down),
            b'k' => self.focus_dir(Direction::Up),
            b'l' => self.focus_dir(Direction::Right),
            b'o' => self.cycle_focus(),
            b'z' => {
                if let Some(t) = self.tabs.get_mut(self.active) {
                    t.zoomed = !t.zoomed;
                }
                self.relayout();
            }
            b'x' => {
                if let Some(id) = self.tabs.get(self.active).map(|t| t.focused) {
                    self.remove_pane(id);
                }
            }
            b'w' => self.next_waiting(),
            b'd' => {
                if let Some(c) = self.clients.get_mut(&cid) {
                    let _ = write_msg(&mut c.stream, &ServerMsg::Detached);
                    c.attached = false;
                }
            }
            b'?' => self.set_mode(cid, Mode::Help),
            _ => self.flash(format!(
                "unknown key after Ctrl-g: {:?} (Ctrl-g ? for help)",
                key as char
            )),
        }
        self.dirty = true;
    }

    /// `<name> [agent] [prompt…]` typed at the Ctrl-g a prompt.
    fn submit_prompt(&mut self, input: &str) {
        let mut parts = input.trim().splitn(3, ' ');
        let Some(name) = parts.next().filter(|s| !s.is_empty()) else {
            return;
        };
        let agent = parts.next().unwrap_or("claude").to_string();
        let prompt = parts.next().map(str::to_string);
        let cwd = self.current_cwd();
        let resp = self.create(name, Some(agent), &cwd, true, prompt);
        match resp {
            Response::Err(e) => self.flash(e),
            _ => self.flash(format!("created {name}")),
        }
    }

    fn send_to_focused(&mut self, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        if let Some(id) = self.tabs.get(self.active).map(|t| t.focused)
            && let Some(p) = self.panes.get_mut(&id)
        {
            p.write_input(bytes);
        }
    }

    // ------------------------------------------------------------- requests

    fn on_request(&mut self, req: Request) -> Response {
        match req {
            Request::Ping => Response::Ok("pong".into()),
            Request::List => Response::Tabs(self.tab_infos()),
            Request::New {
                name,
                agent,
                cwd,
                worktree,
                prompt,
            } => self.create(&name, agent, &cwd, worktree, prompt),
            Request::Kill {
                name,
                force,
                delete_branch,
                keep_worktree,
            } => {
                match self.kill_tab(
                    &name,
                    &Cleanup {
                        force,
                        delete_branch,
                        keep_worktree,
                    },
                ) {
                    Ok(notes) => Response::Ok(notes.join("\n")),
                    Err(e) => Response::Err(format!("{e:#}")),
                }
            }
            Request::SendKeys { name, text, enter } => {
                let Some(t) = self.tabs.iter().find(|t| t.name == name) else {
                    return Response::Err(format!("no tab named '{name}'"));
                };
                let id = t.focused;
                if let Some(p) = self.panes.get_mut(&id) {
                    p.write_input(text.as_bytes());
                    if enter {
                        p.write_input(b"\r");
                    }
                }
                Response::Ok(String::new())
            }
            Request::Capture { name } => match self.tabs.iter().find(|t| t.name == name) {
                Some(t) => Response::Text(
                    self.panes
                        .get(&t.focused)
                        .map(|p| p.text())
                        .unwrap_or_default(),
                ),
                None => Response::Err(format!("no tab named '{name}'")),
            },
            Request::Hook { workspace, payload } => {
                let u = hooks::interpret(&payload);
                self.update_agent(&workspace, u.status, &u.kind, &u.detail);
                Response::Ok(String::new())
            }
            Request::Report {
                workspace,
                status,
                message,
            } => {
                self.update_agent(&workspace, Some(status), "report", &message);
                Response::Ok(String::new())
            }
            Request::KillServer => {
                self.running = false;
                Response::Ok("server stopped".into())
            }
        }
    }

    fn create(
        &mut self,
        name: &str,
        agent: Option<String>,
        cwd: &str,
        worktree: bool,
        prompt: Option<String>,
    ) -> Response {
        if let Err(e) = workspace::validate_name(name) {
            return Response::Err(format!("{e:#}"));
        }
        if self.tabs.iter().any(|t| t.name == name) {
            return Response::Err(format!("a tab named '{name}' already exists"));
        }
        let result = match agent {
            None => self
                .new_tab(name, None, cwd, None)
                .map(|_| format!("created {name} in {cwd}")),
            Some(agent) => (|| {
                let prepared = workspace::prepare(name, &agent, Path::new(cwd), worktree)?;
                let dir = prepared.dir.to_string_lossy().to_string();
                let command = workspace::agent_command(&agent, prompt.as_deref());
                let mut msg = format!("created {name} ({agent}) in {dir}");
                if let Some(b) = &prepared.branch {
                    msg.push_str(&format!("\nbranch: {b}"));
                }
                let meta = Agent {
                    agent: agent.clone(),
                    status: Status::Starting,
                    detail: String::new(),
                    workdir: prepared.clone(),
                    updated_at: now(),
                };
                if let Err(e) = self.new_tab(name, Some(&command), &dir, Some(meta)) {
                    let _ = workspace::cleanup(
                        &prepared,
                        &Cleanup {
                            force: true,
                            keep_worktree: false,
                            delete_branch: true,
                        },
                    );
                    return Err(e);
                }
                self.log(name, "created", &format!("agent: {agent}"));
                Ok(msg)
            })(),
        };
        match result {
            Ok(m) => Response::Ok(m),
            Err(e) => Response::Err(format!("{e:#}")),
        }
    }

    fn kill_tab(&mut self, name: &str, opts: &Cleanup) -> Result<Vec<String>> {
        let idx = self
            .tabs
            .iter()
            .position(|t| t.name == name)
            .with_context(|| format!("no tab named '{name}'"))?;
        let notes = match &self.tabs[idx].agent {
            Some(a) => workspace::cleanup(&a.workdir, opts)?,
            None => vec![],
        };
        for id in self.tabs[idx].root.panes() {
            self.remove_pane(id);
        }
        Ok(notes)
    }

    fn update_agent(&mut self, name: &str, status: Option<Status>, kind: &str, detail: &str) {
        self.log(name, kind, detail);
        let Some(agent) = self
            .tabs
            .iter_mut()
            .find(|t| t.name == name)
            .and_then(|t| t.agent.as_mut())
        else {
            return;
        };
        if let Some(s) = status {
            agent.status = s;
        }
        if !detail.is_empty() || status.is_some() {
            agent.detail = detail.to_string();
        }
        agent.updated_at = now();
        if status == Some(Status::Waiting) {
            self.flash(format!("◆ {name} needs you: {detail}   (Ctrl-g w to jump)"));
        }
        self.dirty = true;
    }

    fn log(&self, workspace: &str, kind: &str, detail: &str) {
        if let Some(s) = &self.store {
            let _ = s.record(workspace, kind, detail);
        }
    }

    // ---------------------------------------------------------- tabs, panes

    fn pane_area(&self) -> Rect {
        let (cols, rows) = self.size;
        let sb = sidebar_width(cols);
        Rect {
            x: sb,
            y: 1,
            w: cols.saturating_sub(sb),
            h: rows.saturating_sub(2),
        }
    }

    fn tab_layout(&self, tab: &Tab) -> Vec<(PaneId, Rect)> {
        let area = self.pane_area();
        if tab.zoomed {
            vec![(tab.focused, area)]
        } else {
            tab.root.layout(area)
        }
    }

    fn relayout(&mut self) {
        let sizes: Vec<(PaneId, Rect)> =
            self.tabs.iter().flat_map(|t| self.tab_layout(t)).collect();
        for (id, area) in sizes {
            if let Some(p) = self.panes.get_mut(&id) {
                let (rows, cols) = layout::content_size(area);
                p.resize(rows, cols);
            }
        }
        self.dirty = true;
    }

    fn spawn_pane(
        &mut self,
        tab_name: &str,
        command: Option<&str>,
        title: Option<&str>,
        cwd: &str,
    ) -> Result<PaneId> {
        let id = self.next_pane;
        self.next_pane += 1;
        let (rows, cols) = layout::content_size(self.pane_area());
        let mut env = vec![
            ("GLASSMUX_WORKSPACE".to_string(), tab_name.to_string()),
            (
                "GLASSMUX_SOCKET".to_string(),
                self.socket.to_string_lossy().to_string(),
            ),
        ];
        if let Ok(home) = std::env::var("GLASSMUX_HOME") {
            env.push(("GLASSMUX_HOME".into(), home));
        }
        let pane = Pane::spawn(
            id,
            Spawn {
                command,
                title,
                cwd,
                env,
                rows,
                cols,
            },
            self.events.clone(),
        )?;
        self.panes.insert(id, pane);
        Ok(id)
    }

    fn new_tab(
        &mut self,
        name: &str,
        command: Option<&str>,
        cwd: &str,
        agent: Option<Agent>,
    ) -> Result<()> {
        let title = agent.as_ref().map(|a| a.agent.clone());
        let id = self.spawn_pane(name, command, title.as_deref(), cwd)?;
        self.tabs.push(Tab {
            name: name.to_string(),
            root: Node::Leaf(id),
            focused: id,
            zoomed: false,
            cwd: cwd.to_string(),
            agent,
        });
        self.active = self.tabs.len() - 1;
        self.relayout();
        Ok(())
    }

    fn split(&mut self, dir: Split) {
        let Some(tab) = self.tabs.get(self.active) else {
            return;
        };
        let (name, cwd, target) = (tab.name.clone(), tab.cwd.clone(), tab.focused);
        match self.spawn_pane(&name, None, None, &cwd) {
            Ok(id) => {
                let tab = &mut self.tabs[self.active];
                tab.root.split(target, dir, id);
                tab.focused = id;
                tab.zoomed = false;
                self.relayout();
            }
            Err(e) => self.flash(format!("{e:#}")),
        }
    }

    fn remove_pane(&mut self, id: PaneId) {
        if self.panes.remove(&id).is_none() {
            return; // already gone (e.g. closed by us, then its reader hit EOF)
        }
        if let Some(ti) = self.tabs.iter().position(|t| t.root.panes().contains(&id)) {
            let root = std::mem::replace(&mut self.tabs[ti].root, Node::Leaf(0));
            match root.remove(id) {
                Some(rest) => {
                    let tab = &mut self.tabs[ti];
                    if tab.focused == id {
                        tab.focused = rest.panes()[0];
                    }
                    tab.root = rest;
                }
                None => {
                    let tab = self.tabs.remove(ti);
                    if tab.agent.is_some() {
                        self.log(&tab.name, "closed", "tab closed");
                    }
                    if self.active >= self.tabs.len() {
                        self.active = self.tabs.len().saturating_sub(1);
                    } else if ti < self.active {
                        self.active -= 1;
                    }
                }
            }
        }
        if self.tabs.is_empty() {
            self.running = false;
        }
        self.relayout();
    }

    fn select_tab(&mut self, i: usize) {
        if i < self.tabs.len() {
            self.active = i;
            self.relayout();
        }
    }

    fn focus_dir(&mut self, dir: Direction) {
        let Some(tab) = self.tabs.get(self.active) else {
            return;
        };
        let areas = self.tab_layout(tab);
        if let Some(n) = layout::neighbor(&areas, tab.focused, dir) {
            self.tabs[self.active].focused = n;
            self.dirty = true;
        }
    }

    fn cycle_focus(&mut self) {
        if let Some(tab) = self.tabs.get_mut(self.active) {
            let ids = tab.root.panes();
            let pos = ids.iter().position(|&i| i == tab.focused).unwrap_or(0);
            tab.focused = ids[(pos + 1) % ids.len()];
            tab.zoomed = false;
            self.relayout();
        }
    }

    fn next_waiting(&mut self) {
        let n = self.tabs.len();
        let found = (1..=n).map(|k| (self.active + k) % n.max(1)).find(|&i| {
            self.tabs[i]
                .agent
                .as_ref()
                .is_some_and(|a| a.status == Status::Waiting)
        });
        match found {
            Some(i) => self.select_tab(i),
            None => self.flash("no agent is waiting for you"),
        }
    }

    fn current_cwd(&self) -> String {
        self.tabs
            .get(self.active)
            .map(|t| match &t.agent {
                // New agent workspaces branch off the repo, not another worktree.
                Some(a) => a
                    .workdir
                    .repo
                    .as_ref()
                    .map(|r| r.to_string_lossy().to_string())
                    .unwrap_or(t.cwd.clone()),
                None => t.cwd.clone(),
            })
            .unwrap_or_else(|| self.default_cwd.clone())
    }

    fn unique_name(&self, base: &str) -> String {
        let taken = |n: &str| self.tabs.iter().any(|t| t.name == n);
        if !taken(base) {
            return base.to_string();
        }
        (2..)
            .map(|i| format!("{base}-{i}"))
            .find(|n| !taken(n))
            .expect("infinite range")
    }

    fn flash(&mut self, msg: impl Into<String>) {
        self.message = Some((msg.into(), Instant::now()));
        self.dirty = true;
    }

    // -------------------------------------------------------------- drawing

    fn tab_infos(&self) -> Vec<TabInfo> {
        self.tabs
            .iter()
            .enumerate()
            .map(|(i, t)| TabInfo {
                index: i,
                name: t.name.clone(),
                panes: t.root.panes().len(),
                active: i == self.active,
                agent: t.agent.as_ref().map(|a| AgentInfo {
                    agent: a.agent.clone(),
                    status: a.status,
                    detail: a.detail.clone(),
                    dir: a.workdir.dir.to_string_lossy().to_string(),
                    branch: a.workdir.branch.clone(),
                    updated_at: a.updated_at,
                }),
            })
            .collect()
    }

    fn broadcast(&mut self) {
        self.dirty = false;
        if !self.clients.values().any(|c| c.attached) {
            return;
        }
        let (cols, rows) = self.size;
        let tabs = self.tab_infos();
        let mut panes = vec![];
        let mut cursor = None;
        if let Some(tab) = self.tabs.get(self.active) {
            for (id, area) in self.tab_layout(tab) {
                let Some(p) = self.panes.get(&id) else {
                    continue;
                };
                let focused = id == tab.focused;
                if focused {
                    cursor = p.cursor().map(|(r, c)| (area.x + c, area.y + 1 + r));
                }
                panes.push(PaneView {
                    id,
                    title: p.title.clone(),
                    focused,
                    area,
                    lines: p.lines(),
                });
            }
        }
        let message = self
            .message
            .as_ref()
            .map(|(m, _)| m.clone())
            .unwrap_or_default();
        let mut dead = vec![];
        for (cid, c) in self.clients.iter_mut().filter(|(_, c)| c.attached) {
            let frame = Frame {
                cols,
                rows,
                tabs: tabs.clone(),
                sidebar: sidebar_width(cols),
                panes: panes.clone(),
                cursor: if c.mode == Mode::Normal { cursor } else { None },
                mode: c.mode.clone(),
                message: message.clone(),
            };
            if write_msg(&mut c.stream, &ServerMsg::Frame(Box::new(frame))).is_err() {
                dead.push(*cid);
            }
        }
        for cid in dead {
            self.clients.remove(&cid);
        }
    }
}

/// The sidebar shows when there's room for it.
pub fn sidebar_width(cols: u16) -> u16 {
    if cols >= 80 { 26 } else { 0 }
}
