// Copyright 2026, GenieTerm. Apache-2.0.

use alacritty_terminal::grid::Dimensions;
use alacritty_terminal::index::Line;
use alacritty_terminal::term::cell::{Cell, Flags};
use alacritty_terminal::term::{Term, TermMode};
use alacritty_terminal::vte::ansi::{Color, CursorShape, NamedColor, Rgb};
use serde::Serialize;

use super::commands::{Command, CommandTracker};
use super::Replies;

const FOREGROUND: u32 = 0xe1e4ec;
const BACKGROUND: u32 = 0x121215;
const ANSI: [u32; 16] = [
    0x24242a, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xabb2bf, 0x858795,
    0xff858b, 0xb4db91, 0xffda93, 0x82c7ff, 0xe79aff, 0x77d6df, 0xe1e4ec,
];

pub(super) fn rgb(color: u32) -> Rgb {
    Rgb {
        r: (color >> 16) as u8,
        g: (color >> 8) as u8,
        b: color as u8,
    }
}

fn dim(color: u32) -> u32 {
    let Rgb { r, g, b } = rgb(color);
    let channel = |v: u8| u32::from(v) * 2 / 3;
    channel(r) << 16 | channel(g) << 8 | channel(b)
}

pub(super) fn palette(term: &Term<Replies>, theme: &[u32; 18], index: usize) -> u32 {
    if index < alacritty_terminal::term::color::COUNT {
        if let Some(Rgb { r, g, b }) = term.colors()[index] {
            return u32::from(r) << 16 | u32::from(g) << 8 | u32::from(b);
        }
    }
    let choose = |i: usize, default| {
        if theme[i] <= 0xffffff {
            theme[i]
        } else {
            default
        }
    };
    match index {
        0..16 => choose(index, ANSI[index]),
        16..232 => {
            let n = (index - 16) as u32;
            let channel = |v: u32| if v == 0 { 0 } else { 55 + 40 * v };
            channel(n / 36) << 16 | channel(n / 6 % 6) << 8 | channel(n % 6)
        }
        232..=255 => (8 + 10 * (index - 232) as u32) * 0x010101,
        257 => choose(17, BACKGROUND),
        259..=266 => dim(choose(index - 259, ANSI[index - 259])),
        268 => dim(choose(16, FOREGROUND)),
        _ => choose(16, FOREGROUND),
    }
}

fn color(term: &Term<Replies>, theme: &[u32; 18], color: Color) -> u32 {
    match color {
        Color::Named(name) => palette(term, theme, name as usize),
        Color::Indexed(index) => palette(term, theme, usize::from(index)),
        Color::Spec(Rgb { r, g, b }) => u32::from(r) << 16 | u32::from(g) << 8 | u32::from(b),
    }
}

#[derive(Serialize, PartialEq, Eq)]
struct Style {
    fg: u32,
    bg: u32,
    bold: bool,
    italic: bool,
    underline: bool,
    strike: bool,
}

#[derive(Serialize)]
pub struct Run {
    pub col: usize,
    pub width: usize,
    pub text: String,
    #[serde(flatten)]
    style: Style,
}

#[derive(Serialize)]
pub struct Cursor {
    pub row: i32,
    pub col: usize,
    pub visible: bool,
    pub shape: &'static str,
    pub color: Option<u32>,
}

#[derive(Serialize)]
pub struct Snapshot {
    pub cols: usize,
    pub rows: usize,
    pub offset: usize,
    pub history: usize,
    pub background: u32,
    pub foreground: u32,
    pub lines: Vec<Vec<Run>>,
    pub cursor: Cursor,
    pub appcursor: bool,
    pub bracketedpaste: bool,
    pub altscreen: bool,
    pub mouse: bool,
    pub mousemotion: bool,
    pub mousedrag: bool,
    pub sgrmouse: bool,
    pub utf8mouse: bool,
    pub reportfocus: bool,
    pub atprompt: bool,
    pub prompts: u64,
    pub replace: bool,
    pub shell: String,
    pub directory: String,
    pub input: Option<super::commands::Input>,
    pub commands: Vec<Command>,
    pub latest: Option<Command>,
}

fn runs(term: &Term<Replies>, theme: &[u32; 18], cells: &[Cell]) -> Vec<Run> {
    // Styled whitespace can fill a selected menu item or a full TUI line.
    let end = cells
        .iter()
        .rposition(|cell| {
            cell.c != ' '
                || cell.bg != Color::Named(NamedColor::Background)
                || cell
                    .flags
                    .intersects(Flags::INVERSE | Flags::ALL_UNDERLINES | Flags::STRIKEOUT)
                || cell.zerowidth().is_some_and(|chars| !chars.is_empty())
        })
        .map_or(0, |i| i + 1);
    let mut runs: Vec<Run> = Vec::new();
    let mut last_ascii = false;
    for (col, cell) in cells[..end].iter().enumerate() {
        let flags = cell.flags;
        if flags.intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER) {
            continue;
        }
        let width = if flags.contains(Flags::WIDE_CHAR) {
            2
        } else {
            1
        };
        let mut fg = color(term, theme, cell.fg);
        let mut bg = color(term, theme, cell.bg);
        if flags.contains(Flags::DIM) {
            fg = dim(fg);
        }
        if flags.contains(Flags::INVERSE) {
            std::mem::swap(&mut fg, &mut bg);
        }
        let hidden = flags.contains(Flags::HIDDEN);
        let c = if hidden || cell.c.is_control() {
            ' '
        } else {
            cell.c
        };
        let combining = if hidden {
            &[]
        } else {
            cell.zerowidth().unwrap_or_default()
        };
        let style = Style {
            fg,
            bg,
            bold: flags.contains(Flags::BOLD),
            italic: flags.contains(Flags::ITALIC),
            underline: flags.intersects(Flags::ALL_UNDERLINES),
            strike: flags.contains(Flags::STRIKEOUT),
        };
        let ascii = c.is_ascii() && combining.is_empty() && width == 1;
        if ascii && last_ascii {
            let previous = runs.last_mut().unwrap();
            if previous.style == style && previous.col + previous.width == col {
                previous.text.push(c);
                previous.width += 1;
                continue;
            }
        }
        last_ascii = ascii;
        let mut text = String::from(c);
        text.extend(combining.iter());
        runs.push(Run {
            col,
            width,
            text,
            style,
        });
    }
    runs
}

pub(super) fn snapshot(
    term: &Term<Replies>,
    theme: &[u32; 18],
    tracker: &CommandTracker,
) -> Snapshot {
    let content = term.renderable_content();
    let offset = content.display_offset;
    let rows = term.screen_lines();
    let point = content.cursor.point;
    let row = point.line.0 + offset as i32;
    let cursor = Cursor {
        row,
        col: point.column.0,
        visible: content.cursor.shape != CursorShape::Hidden && (0..rows as i32).contains(&row),
        shape: match content.cursor.shape {
            CursorShape::Beam => "bar",
            CursorShape::Underline => "underline",
            CursorShape::HollowBlock => "outline",
            _ => "block",
        },
        color: term.colors()[NamedColor::Cursor as usize]
            .map(|rgb| u32::from(rgb.r) << 16 | u32::from(rgb.g) << 8 | u32::from(rgb.b)),
    };
    let lines = (0..rows)
        .map(|y| {
            runs(
                term,
                theme,
                &term.grid()[Line(y as i32 - offset as i32)][..],
            )
        })
        .collect();
    let (commands, latest) = tracker.visible(term);
    Snapshot {
        cols: term.columns(),
        rows,
        offset,
        history: term.history_size(),
        lines,
        cursor,
        background: palette(term, theme, NamedColor::Background as usize),
        foreground: palette(term, theme, NamedColor::Foreground as usize),
        appcursor: content.mode.contains(TermMode::APP_CURSOR),
        bracketedpaste: content.mode.contains(TermMode::BRACKETED_PASTE),
        altscreen: content.mode.contains(TermMode::ALT_SCREEN),
        mouse: content.mode.intersects(TermMode::MOUSE_MODE),
        mousemotion: content.mode.contains(TermMode::MOUSE_MOTION),
        mousedrag: content
            .mode
            .intersects(TermMode::MOUSE_DRAG | TermMode::MOUSE_MOTION),
        sgrmouse: content.mode.contains(TermMode::SGR_MOUSE),
        utf8mouse: content.mode.contains(TermMode::UTF8_MOUSE),
        reportfocus: content.mode.contains(TermMode::FOCUS_IN_OUT),
        atprompt: tracker.atprompt && !content.mode.contains(TermMode::ALT_SCREEN),
        prompts: tracker.prompts,
        replace: tracker.replace,
        shell: tracker.shell.clone(),
        directory: tracker.directory.clone(),
        input: tracker.input.clone(),
        commands,
        latest,
    }
}
