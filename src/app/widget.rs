//! Private pipe between the menu bar app and its child. Only display data
//! crosses the pipe. The collector, history, tabs and hit map live here.
use super::*;
use ratatui::backend::TestBackend;
use ratatui::buffer::Buffer;
use ratatui::style::{Color, Modifier};
use serde::{Deserialize, Serialize};
use std::io::{BufRead, Write};
use unicode_width::UnicodeWidthStr;

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Input {
    Key(String),
    Click(u16, u16),
    Scroll(bool),
    View(String),
}

#[derive(Serialize)]
struct Run {
    x: usize,
    y: usize,
    fg: u32,
    bg: u32,
    bold: bool,
    text: String,
}

// Resolve terminal colours here so AppKit only needs sRGB.
fn rgb(color: Color, fallback: u32) -> u32 {
    use Color::*;
    match color {
        Reset => fallback,
        Rgb(r, g, b) => u32::from_be_bytes([0, r, g, b]),
        Indexed(i @ 16..=231) => {
            let level = |n: u8| [0, 95, 135, 175, 215, 255][usize::from(n % 6)];
            let i = i - 16;
            u32::from_be_bytes([0, level(i / 36), level(i / 6), level(i)])
        }
        Indexed(i @ 232..=255) => u32::from(8 + (i - 232) * 10) * 0x010101,
        Indexed(i) => rgb(
            [
                Black,
                Red,
                Green,
                Yellow,
                Blue,
                Magenta,
                Cyan,
                Gray,
                DarkGray,
                LightRed,
                LightGreen,
                LightYellow,
                LightBlue,
                LightMagenta,
                LightCyan,
                White,
            ][i as usize],
            fallback,
        ),
        Black => 0x10151e,
        Red | LightRed => 0xff767b,
        Green | LightGreen => 0x63dfac,
        Yellow | LightYellow => 0xffd47a,
        Blue | LightBlue => 0x80b7ff,
        Magenta | LightMagenta => 0xd79bff,
        Cyan | LightCyan => 0x68dcff,
        Gray => 0xc1cdda,
        DarkGray => 0x7b8da1,
        White => 0xffffff,
    }
}

fn runs(buf: &Buffer, background: u32) -> Vec<Run> {
    let mut out: Vec<Run> = Vec::new();
    for (y, row) in buf.content.chunks(buf.area.width as usize).enumerate() {
        let mut next = 0;
        for (x, c) in row.iter().enumerate() {
            if x < next {
                continue;
            }
            let text = c.symbol();
            next = x + text.width().max(1);
            let mut fg = rgb(c.fg, 0xe5edf7);
            let mut bg = rgb(c.bg, background);
            if c.modifier.contains(Modifier::REVERSED) {
                std::mem::swap(&mut fg, &mut bg);
            }
            if text == " " && bg == background {
                continue;
            }
            let bold = c.modifier.contains(Modifier::BOLD);
            // Keep fallback glyphs on the grid even if their font isn't monospace.
            if let Some(r) = out.last_mut() {
                if r.y == y
                    && r.x + r.text.len() == x
                    && r.fg == fg
                    && r.bg == bg
                    && r.bold == bold
                    && r.text.is_ascii()
                    && text.is_ascii()
                {
                    r.text.push_str(text);
                    continue;
                }
            }
            out.push(Run {
                x,
                y,
                fg,
                bg,
                bold,
                text: text.to_owned(),
            });
        }
    }
    out
}

fn key(s: &str) -> Option<KeyCode> {
    Some(match s {
        "up" => KeyCode::Up,
        "down" => KeyCode::Down,
        "left" => KeyCode::Left,
        "right" => KeyCode::Right,
        "home" => KeyCode::Home,
        "end" => KeyCode::End,
        "pageUp" => KeyCode::PageUp,
        "pageDown" => KeyCode::PageDown,
        "esc" => KeyCode::Esc,
        "backspace" => KeyCode::Backspace,
        "tab" => KeyCode::Tab,
        "backTab" => KeyCode::BackTab,
        "enter" => KeyCode::Enter,
        _ => KeyCode::Char(s.chars().next()?),
    })
}

pub(crate) fn run(cfg: SyswatchConfig) -> Result<()> {
    crate::ui::theme::set_by_name(&cfg.theme);
    let collector = CollectorHandle::spawn(cfg.tick_ms);
    let mut app = App::new(TabId::Overview, cfg);
    let (tx, rx) = mpsc::sync_channel(32);
    std::thread::spawn(move || {
        for line in io::stdin().lock().lines().map_while(Result::ok) {
            if let Ok(event) = serde_json::from_str::<Input>(&line) {
                if tx.send(event).is_err() {
                    break;
                }
            }
        }
    });

    let mut term = Terminal::new(TestBackend::new(132, 44))?;
    app.last_area = Rect::new(0, 0, 132, 44);
    let mut output = io::BufWriter::new(io::stdout().lock());
    let mut view = String::from("full");
    loop {
        let mut dirty = update(&mut app, Some(&collector));
        match rx.recv_timeout(Duration::from_millis(50)) {
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Ok(event) => {
                dirty = true;
                match event {
                    Input::View(mode) => view = mode,
                    Input::Key(s) => {
                        if let Some(k) = key(&s) {
                            if app.handle_key(KeyEvent::from(k)) {
                                break;
                            }
                        }
                    }
                    mouse => {
                        let (kind, column, row) = match mouse {
                            Input::Click(x, y) => (MouseEventKind::Down(MouseButton::Left), x, y),
                            Input::Scroll(true) => (MouseEventKind::ScrollUp, 0, 0),
                            _ => (MouseEventKind::ScrollDown, 0, 0),
                        };
                        app.handle_mouse(MouseEvent {
                            kind,
                            column,
                            row,
                            modifiers: KeyModifiers::NONE,
                        });
                    }
                }
            }
        }
        if !dirty || view == "hidden" {
            continue;
        }
        let Some(s) = app.displayed_snap() else {
            anyhow::ensure!(!app.collector_stalled, "collector failed");
            continue;
        };
        let bg = rgb(crate::ui::palette::bg(), 0x10151e);
        let cells = if view == "full" {
            let frame = term.draw(|f| draw(f, &app, s))?;
            runs(frame.buffer, bg)
        } else {
            Vec::new()
        };
        let mut procs: Vec<_> = s.procs.iter().collect();
        procs.sort_unstable_by(|a, b| b.cpu_pct.total_cmp(&a.cpu_pct));
        let top: Vec<_> = procs
            .iter()
            .take(3)
            .map(|p| serde_json::json!({"name":p.name, "cpu":p.cpu_pct}))
            .collect();
        let data = serde_json::json!({
            "cpu":s.cpu.usage_pct, "used":s.mem.used_bytes, "total":s.mem.total_bytes,
            "gpu":s.gpus.iter().filter_map(|g| g.util_pct).reduce(f32::max),
            "read":s.disk_io.read_iops, "write":s.disk_io.write_iops,
            "top":top, "background":bg, "columns":app.last_area.width,
            "rows":app.last_area.height, "state": if app.collector_stalled {"Stalled"}
                else if app.paused {"Paused"} else if app.scrub_offset > 0 {"History"}
                else {"Live"}, "recording":app.recorder.is_some(),
        });
        serde_json::to_writer(&mut output, &(data, cells))?;
        writeln!(output)?;
        output.flush()?;
    }
    Ok(())
}
