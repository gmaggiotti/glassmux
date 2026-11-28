//! Paints a server `Frame` with ratatui. No state and no decisions: the
//! server already did the layout.

use ratatui::Frame as UiFrame;
use ratatui::buffer::Buffer;
use ratatui::layout::Rect as UiRect;
use ratatui::style::{Color as UiColor, Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear, Paragraph, Wrap};

use crate::protocol::*;

const ACCENT: UiColor = UiColor::Green;

pub fn status_color(s: Status) -> UiColor {
    match s {
        Status::Starting => UiColor::Gray,
        Status::Working => UiColor::Green,
        Status::Waiting => UiColor::Yellow,
        Status::Idle => UiColor::Cyan,
        Status::Exited => UiColor::DarkGray,
    }
}

fn color(c: Color) -> UiColor {
    match c {
        Color::Default => UiColor::Reset,
        Color::Idx(i) => UiColor::Indexed(i),
        Color::Rgb(r, g, b) => UiColor::Rgb(r, g, b),
    }
}

fn run_style(r: &Run) -> Style {
    let mut m = Modifier::empty();
    for (flag, modifier) in [
        (BOLD, Modifier::BOLD),
        (DIM, Modifier::DIM),
        (ITALIC, Modifier::ITALIC),
        (UNDERLINE, Modifier::UNDERLINED),
        (INVERSE, Modifier::REVERSED),
    ] {
        if r.flags & flag != 0 {
            m |= modifier;
        }
    }
    Style::new().fg(color(r.fg)).bg(color(r.bg)).add_modifier(m)
}

pub fn draw(f: &mut UiFrame, frame: &Frame) {
    let screen = f.area();
    let buf = f.buffer_mut();
    let dim = Style::new().fg(UiColor::DarkGray);

    draw_tab_bar(buf, screen, frame);
    if frame.sidebar > 0 {
        draw_sidebar(buf, frame);
    }

    // Panes: title row, then content.
    let pane_area = UiRect::new(
        frame.sidebar,
        1,
        frame.cols.saturating_sub(frame.sidebar),
        frame.rows.saturating_sub(2),
    )
    .intersection(screen);
    for p in &frame.panes {
        let a = UiRect::new(p.area.x, p.area.y, p.area.w, p.area.h).intersection(screen);
        if a.is_empty() {
            continue;
        }
        let title_style = if p.focused {
            Style::new().fg(ACCENT).add_modifier(Modifier::BOLD)
        } else {
            dim
        };
        buf.set_string(a.x, a.y, "─".repeat(a.width as usize), title_style);
        buf.set_stringn(
            a.x + 1,
            a.y,
            format!(" {} ", p.title),
            a.width.saturating_sub(2) as usize,
            title_style,
        );
        for (row, runs) in p.lines.iter().enumerate() {
            let y = a.y + 1 + row as u16;
            if y >= a.bottom() {
                break;
            }
            let mut x = a.x;
            for r in runs {
                if x >= a.right() {
                    break;
                }
                let (nx, _) =
                    buf.set_stringn(x, y, &r.text, (a.right() - x) as usize, run_style(r));
                x = nx;
            }
        }
    }

    // Anything in the pane area no pane covers is a split separator.
    for y in pane_area.top()..pane_area.bottom() {
        for x in pane_area.left()..pane_area.right() {
            let covered = frame.panes.iter().any(|p| {
                x >= p.area.x && x < p.area.right() && y >= p.area.y && y < p.area.bottom()
            });
            if !covered && let Some(cell) = buf.cell_mut((x, y)) {
                cell.set_symbol("│").set_style(dim);
            }
        }
    }

    draw_status_line(buf, screen, frame);

    if frame.mode == Mode::Help {
        draw_help(f, screen);
    } else if let Some((x, y)) = frame.cursor
        && x < screen.right()
        && y < screen.bottom()
    {
        f.set_cursor_position((x, y));
    }
}

fn draw_tab_bar(buf: &mut Buffer, screen: UiRect, frame: &Frame) {
    let bar = Style::new().bg(UiColor::Rgb(30, 33, 40));
    buf.set_style(UiRect::new(0, 0, screen.width, 1), bar);
    let mut x =
        buf.set_stringn(
            0,
            0,
            " glassmux ",
            screen.width as usize,
            Style::new()
                .fg(UiColor::Black)
                .bg(ACCENT)
                .add_modifier(Modifier::BOLD),
        )
        .0 + 1;
    for t in &frame.tabs {
        let icon = t
            .agent
            .as_ref()
            .map(|a| format!(" {}", a.status.icon()))
            .unwrap_or_default();
        let label = format!(" {}:{}{} ", t.index + 1, t.name, icon);
        let mut style = bar.fg(UiColor::Gray);
        if let Some(a) = &t.agent {
            style = style.fg(status_color(a.status));
        }
        if t.active {
            style = style.add_modifier(Modifier::BOLD | Modifier::REVERSED);
        }
        if x >= screen.right() {
            break;
        }
        x = buf
            .set_stringn(x, 0, label, (screen.right() - x) as usize, style)
            .0;
    }
}

fn draw_sidebar(buf: &mut Buffer, frame: &Frame) {
    let area = UiRect::new(0, 1, frame.sidebar, frame.rows.saturating_sub(2));
    let block = Block::default()
        .borders(Borders::RIGHT)
        .border_style(Style::new().fg(UiColor::DarkGray))
        .title(" workspaces ");
    let inner = block.inner(area);
    ratatui::widgets::Widget::render(block, area, buf);
    let w = inner.width as usize;
    let mut y = inner.y;
    for t in &frame.tabs {
        if y + 1 >= inner.bottom() {
            break;
        }
        let marker = if t.active { "▌" } else { " " };
        let (icon, name_style, detail) = match &t.agent {
            Some(a) => {
                let mut s = Style::new()
                    .fg(status_color(a.status))
                    .add_modifier(Modifier::BOLD);
                if a.status == Status::Waiting {
                    s = s.add_modifier(Modifier::REVERSED);
                }
                let d = if a.detail.is_empty() {
                    format!("{} · {}", a.agent, a.status.as_str())
                } else {
                    a.detail.clone()
                };
                (a.status.icon(), s, d)
            }
            None => (
                " ",
                Style::new().fg(UiColor::Gray),
                format!("{} pane{}", t.panes, if t.panes == 1 { "" } else { "s" }),
            ),
        };
        buf.set_stringn(
            inner.x,
            y,
            format!("{marker}{icon} {}", t.name),
            w,
            name_style,
        );
        buf.set_stringn(
            inner.x,
            y + 1,
            format!("   {detail}"),
            w,
            Style::new().fg(UiColor::DarkGray),
        );
        y += 2;
    }
}

fn draw_status_line(buf: &mut Buffer, screen: UiRect, frame: &Frame) {
    let y = screen.bottom().saturating_sub(1);
    let base = Style::new().bg(UiColor::Rgb(30, 33, 40)).fg(UiColor::Gray);
    buf.set_style(UiRect::new(0, y, screen.width, 1), base);
    let (text, style) = match &frame.mode {
        Mode::Prefix => (
            " Ctrl-g › c tab · a agent · | split · - split · hjkl/arrows focus · z zoom · x close · w waiting · n/p tabs · d detach · ? help".to_string(),
            base.fg(UiColor::Black).bg(UiColor::Yellow),
        ),
        Mode::Prompt { label, input } => (format!(" {label} › {input}█   (enter create · esc cancel)"), base.fg(ACCENT)),
        _ if !frame.message.is_empty() => (format!(" {}", frame.message), base.fg(UiColor::Yellow)),
        _ => {
            let waiting = frame.tabs.iter().filter(|t| t.agent.as_ref().is_some_and(|a| a.status == Status::Waiting)).count();
            let w = if waiting > 0 { format!("   ◆ {waiting} waiting (Ctrl-g w)") } else { String::new() };
            (format!(" Ctrl-g ? help · Ctrl-g a new agent · Ctrl-g d detach{w}"), base)
        }
    };
    buf.set_stringn(0, y, text, screen.width as usize, style);
}

fn draw_help(f: &mut UiFrame, screen: UiRect) {
    let text = "\
Prefix: Ctrl-g, then:

  a        new agent workspace (name [agent] [prompt])
  c        new shell tab
  1-9 n p  go to tab / next / previous
  w        jump to the next agent waiting for you
  | or s   split right       - or v   split down
  h j k l  move focus (arrow keys work too)
  o        next pane         z        zoom pane
  x        close pane        d        detach
  Ctrl-g   send a literal Ctrl-g

From any shell:  glassmux ls · new · capture · send-keys · kill

Press any key to close.";
    let w = 64.min(screen.width);
    let h = 19.min(screen.height);
    let area = UiRect::new((screen.width - w) / 2, (screen.height - h) / 2, w, h);
    f.render_widget(Clear, area);
    f.render_widget(
        Paragraph::new(text).wrap(Wrap { trim: false }).block(
            Block::default()
                .borders(Borders::ALL)
                .title(" glassmux help ")
                .border_style(Style::new().fg(ACCENT)),
        ),
        area,
    );
}
