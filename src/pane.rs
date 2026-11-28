//! A pane: one program running in its own pseudo-terminal, plus a VT100
//! parser that keeps the current screen so any client can redraw it.

use anyhow::{Context, Result};
use portable_pty::{Child, CommandBuilder, MasterPty, PtySize, native_pty_system};
use std::io::{Read, Write};
use std::num::NonZeroU16;
use std::sync::mpsc::Sender;

use crate::layout::PaneId;
use crate::protocol::{self, Color, Run};
use crate::server::Event;

const SCROLLBACK: usize = 5000;

pub struct Pane {
    /// Short label for the title bar (program name).
    pub title: String,
    parser: vt100::Parser,
    master: Box<dyn MasterPty + Send>,
    writer: Box<dyn Write + Send>,
    child: Box<dyn Child + Send + Sync>,
    size: (u16, u16),
}

pub struct Spawn<'a> {
    /// Shell command line; None starts the user's shell.
    pub command: Option<&'a str>,
    /// Title bar label; defaults to the program name.
    pub title: Option<&'a str>,
    pub cwd: &'a str,
    pub env: Vec<(String, String)>,
    pub rows: u16,
    pub cols: u16,
}

fn nz(v: u16) -> NonZeroU16 {
    NonZeroU16::new(v.max(1)).expect("max(1) is non-zero")
}

pub fn user_shell() -> String {
    std::env::var("SHELL")
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "/bin/sh".into())
}

impl Pane {
    /// Start the program and a thread that forwards its output as
    /// `Event::PaneOutput` (and `Event::PaneExited` at EOF).
    pub fn spawn(id: PaneId, spec: Spawn<'_>, events: Sender<Event>) -> Result<Pane> {
        let size = PtySize {
            rows: spec.rows.max(1),
            cols: spec.cols.max(1),
            pixel_width: 0,
            pixel_height: 0,
        };
        let pair = native_pty_system()
            .openpty(size)
            .context("could not open a pseudo-terminal")?;

        let shell = user_shell();
        let (mut cmd, title) = match spec.command {
            Some(line) => {
                let mut c = CommandBuilder::new("/bin/sh");
                c.arg("-c");
                c.arg(line);
                let first = line.split_whitespace().next().unwrap_or("sh");
                (c, first.rsplit('/').next().unwrap_or(first).to_string())
            }
            None => {
                let name = shell.rsplit('/').next().unwrap_or("sh").to_string();
                (CommandBuilder::new(&shell), name)
            }
        };
        cmd.cwd(spec.cwd);
        cmd.env("TERM", "xterm-256color");
        cmd.env("COLORTERM", "truecolor");
        cmd.env("GLASSMUX", "1");
        cmd.env_remove("TMUX");
        for (k, v) in &spec.env {
            cmd.env(k, v);
        }

        let title = spec.title.map(str::to_string).unwrap_or(title);
        let child = pair
            .slave
            .spawn_command(cmd)
            .context("could not start the program")?;
        drop(pair.slave);
        let mut reader = pair.master.try_clone_reader()?;
        let writer = pair.master.take_writer()?;

        std::thread::spawn(move || {
            let mut buf = [0u8; 16 * 1024];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        if events
                            .send(Event::PaneOutput(id, buf[..n].to_vec()))
                            .is_err()
                        {
                            return;
                        }
                    }
                }
            }
            let _ = events.send(Event::PaneExited(id));
        });

        Ok(Pane {
            title,
            parser: vt100::Parser::new(nz(spec.rows), nz(spec.cols), SCROLLBACK),
            master: pair.master,
            writer,
            child,
            size: (spec.rows.max(1), spec.cols.max(1)),
        })
    }

    /// Feed program output into the screen model. Returns bytes to write back
    /// to the program for terminal queries it made (cursor position, device
    /// attributes) — some programs wait for these answers.
    pub fn process(&mut self, bytes: &[u8]) -> Vec<u8> {
        self.parser.process(bytes);
        let mut reply = Vec::new();
        if contains(bytes, b"\x1b[6n") {
            let (row, col) = self.parser.screen().cursor_position();
            reply.extend(format!("\x1b[{};{}R", row + 1, col + 1).into_bytes());
        }
        if contains(bytes, b"\x1b[c") || contains(bytes, b"\x1b[0c") {
            reply.extend(b"\x1b[?62;22c");
        }
        if contains(bytes, b"\x1b[>c") || contains(bytes, b"\x1b[>0c") {
            reply.extend(b"\x1b[>0;0;0c");
        }
        reply
    }

    pub fn write_input(&mut self, bytes: &[u8]) {
        let _ = self.writer.write_all(bytes);
        let _ = self.writer.flush();
    }

    /// Resize the terminal (rows, cols). No-op if unchanged.
    pub fn resize(&mut self, rows: u16, cols: u16) {
        let (rows, cols) = (rows.max(1), cols.max(1));
        if self.size == (rows, cols) {
            return;
        }
        self.size = (rows, cols);
        self.parser.screen_mut().set_size(nz(rows), nz(cols));
        let _ = self.master.resize(PtySize {
            rows,
            cols,
            pixel_width: 0,
            pixel_height: 0,
        });
    }

    pub fn kill(&mut self) {
        let _ = self.child.kill();
    }

    /// Plain text of the visible screen, trailing blanks trimmed.
    pub fn text(&self) -> String {
        let s = self.parser.screen().contents();
        s.lines()
            .map(str::trim_end)
            .collect::<Vec<_>>()
            .join("\n")
            .trim_end()
            .to_string()
    }

    /// Cursor (row, col) within the pane, or None when the program hid it.
    pub fn cursor(&self) -> Option<(u16, u16)> {
        let screen = self.parser.screen();
        (!screen.hide_cursor()).then(|| screen.cursor_position())
    }

    /// The visible screen as styled runs, one Vec per row.
    pub fn lines(&self) -> Vec<Vec<Run>> {
        let screen = self.parser.screen();
        let (rows, cols) = self.size;
        (0..rows)
            .map(|r| {
                let mut runs: Vec<Run> = vec![];
                for c in 0..cols {
                    let Some(cell) = screen.cell(r, c) else {
                        continue;
                    };
                    if cell.is_wide_continuation() {
                        continue;
                    }
                    let text = if cell.has_contents() {
                        cell.contents()
                    } else {
                        " "
                    };
                    let (fg, bg, flags) =
                        (color(cell.fgcolor()), color(cell.bgcolor()), flags(cell));
                    match runs.last_mut() {
                        Some(last) if last.fg == fg && last.bg == bg && last.flags == flags => {
                            last.text.push_str(text)
                        }
                        _ => runs.push(Run {
                            text: text.to_string(),
                            fg,
                            bg,
                            flags,
                        }),
                    }
                }
                runs
            })
            .collect()
    }
}

impl Drop for Pane {
    fn drop(&mut self) {
        self.kill();
    }
}

fn color(c: vt100::Color) -> Color {
    match c {
        vt100::Color::Default => Color::Default,
        vt100::Color::Idx(i) => Color::Idx(i),
        vt100::Color::Rgb(r, g, b) => Color::Rgb(r, g, b),
    }
}

fn flags(cell: &vt100::Cell) -> u8 {
    let mut f = 0;
    if cell.bold() {
        f |= protocol::BOLD;
    }
    if cell.dim() {
        f |= protocol::DIM;
    }
    if cell.italic() {
        f |= protocol::ITALIC;
    }
    if cell.underline() {
        f |= protocol::UNDERLINE;
    }
    if cell.inverse() {
        f |= protocol::INVERSE;
    }
    f
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}
