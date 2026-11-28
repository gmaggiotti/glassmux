//! Talking to the server: starting it when needed, one-shot requests, and
//! the interactive attached client.

use anyhow::{Context, Result, bail};
use ratatui::crossterm::{
    execute,
    terminal::{self, EnterAlternateScreen, LeaveAlternateScreen},
};
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::paths;
use crate::protocol::*;
use crate::render;

pub fn connect() -> Result<UnixStream> {
    let path = paths::socket_path()?;
    UnixStream::connect(&path)
        .with_context(|| format!("no glassmux server running ({})", path.display()))
}

/// Connect, starting a background server first if none is running.
pub fn connect_or_start() -> Result<UnixStream> {
    if let Ok(s) = connect() {
        return Ok(s);
    }
    start_server()?;
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        match connect() {
            Ok(s) => return Ok(s),
            Err(e) if Instant::now() > deadline => {
                return Err(e.context("server did not start; see ~/.glassmux/server.log"));
            }
            Err(_) => std::thread::sleep(Duration::from_millis(30)),
        }
    }
}

/// Launch `glassmux server` detached from this terminal (own session, output
/// to `server.log`) so it survives the client exiting.
fn start_server() -> Result<()> {
    let exe = std::env::current_exe()?;
    let log = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(paths::home()?.join("server.log"))?;
    let mut cmd = Command::new(exe);
    cmd.arg("server")
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log);
    // SAFETY: setsid is async-signal-safe and only detaches the child from
    // our controlling terminal.
    unsafe {
        cmd.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    cmd.spawn().context("could not start the glassmux server")?;
    Ok(())
}

/// Send one request and wait for the response.
pub fn request_on(mut stream: UnixStream, req: Request) -> Result<Response> {
    write_msg(&mut stream, &ClientMsg::Request(req))?;
    loop {
        match read_msg::<_, ServerMsg>(&mut stream)? {
            Some(ServerMsg::Response(r)) => return Ok(r),
            Some(_) => continue,
            None => bail!("server closed the connection"),
        }
    }
}

pub fn request(req: Request) -> Result<Response> {
    request_on(connect()?, req)
}

/// Run the interactive client until detach or server exit.
pub fn attach() -> Result<()> {
    let stream = connect_or_start()?;
    let (cols, rows) = terminal::size().unwrap_or((80, 24));
    let cwd = std::env::current_dir()?.to_string_lossy().to_string();
    let writer = Arc::new(Mutex::new(stream.try_clone()?));
    send(&writer, &ClientMsg::Attach { cols, rows, cwd })?;

    terminal::enable_raw_mode()?;
    execute!(std::io::stdout(), EnterAlternateScreen)?;
    let result = run_attached(stream, writer, (cols, rows));
    let _ = terminal::disable_raw_mode();
    let _ = execute!(
        std::io::stdout(),
        LeaveAlternateScreen,
        ratatui::crossterm::cursor::Show
    );

    match result {
        Ok(reason) => {
            println!("[glassmux: {reason}]");
            // The stdin thread is blocked in read(); exit the process outright.
            std::process::exit(0);
        }
        Err(e) => Err(e),
    }
}

fn send(writer: &Arc<Mutex<UnixStream>>, msg: &ClientMsg) -> Result<()> {
    let mut w = writer
        .lock()
        .map_err(|_| anyhow::anyhow!("socket lock poisoned"))?;
    write_msg(&mut *w, msg)
}

fn run_attached(
    mut stream: UnixStream,
    writer: Arc<Mutex<UnixStream>>,
    size: (u16, u16),
) -> Result<&'static str> {
    // Create the terminal before the stdin thread starts: setup may query
    // the terminal, and the answer must not be swallowed by that thread.
    let mut term =
        ratatui::Terminal::new(ratatui::backend::CrosstermBackend::new(std::io::stdout()))?;
    term.clear()?;

    // Keystrokes: forward raw bytes; the server interprets the prefix key.
    let w = writer.clone();
    std::thread::spawn(move || {
        let mut stdin = std::io::stdin().lock();
        let mut buf = [0u8; 4096];
        while let Ok(n) = stdin.read(&mut buf) {
            if n == 0 || send(&w, &ClientMsg::Input(buf[..n].to_vec())).is_err() {
                break;
            }
        }
    });

    // Terminal size: poll (portable, and cheap at this rate).
    let w = writer.clone();
    std::thread::spawn(move || {
        let mut last = size;
        loop {
            std::thread::sleep(Duration::from_millis(150));
            if let Ok(now) = terminal::size()
                && now != last
            {
                last = now;
                if send(
                    &w,
                    &ClientMsg::Resize {
                        cols: now.0,
                        rows: now.1,
                    },
                )
                .is_err()
                {
                    break;
                }
            }
        }
    });

    loop {
        match read_msg::<_, ServerMsg>(&mut stream)? {
            Some(ServerMsg::Frame(frame)) => {
                term.draw(|f| render::draw(f, &frame))?;
                std::io::stdout().flush()?;
            }
            Some(ServerMsg::Detached) => return Ok("detached"),
            Some(ServerMsg::Exit) | None => return Ok("server exited"),
            Some(ServerMsg::Response(_)) => {}
        }
    }
}
