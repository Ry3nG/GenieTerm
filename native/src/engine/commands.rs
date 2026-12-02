// Copyright 2026, GenieTerm. Apache-2.0.

use std::borrow::Cow;
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Weak};

use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Column, Line, Point};
use alacritty_terminal::term::cell::{CellExtra, Flags};
use alacritty_terminal::term::{Term, TermMode};
use alacritty_terminal::vte::Perform;
use base64::Engine as _;
use serde::Serialize;
use serde_json::Value;

use super::Replies;

pub(super) enum Action {
    Prompt,
    Directory(String),
    Shell(String, bool),
    Input(Option<Input>),
    Start(String),
    Finish(Option<i32>),
    Restart,
    Glyph,
}

pub(super) struct Mark {
    genie: bool,
    action: Action,
}

pub(super) struct Observer {
    await_glyph: bool,
    pub event: Option<Mark>,
}

impl Observer {
    pub fn new(await_glyph: bool) -> Self {
        Self {
            await_glyph,
            event: None,
        }
    }
}

impl Perform for Observer {
    fn print(&mut self, c: char) {
        if self.await_glyph && !c.is_whitespace() {
            self.event = Some(Mark {
                genie: true,
                action: Action::Glyph,
            });
        }
    }

    fn osc_dispatch(&mut self, fields: &[&[u8]], _bell: bool) {
        let [kind, op, tail @ ..] = fields else {
            return;
        };
        if *kind == b"7" && op.starts_with(b"file://") && op.len() < 8192 {
            let uri = String::from_utf8_lossy(op).into_owned();
            self.event = Some(Mark {
                genie: false,
                action: Action::Directory(uri),
            });
            return;
        }
        let genie = *kind == b"16162";
        if !genie && *kind != b"133" {
            return;
        }
        let json = || {
            if !genie || tail.iter().map(|field| field.len()).sum::<usize>() > 64 * 1024 {
                return None;
            }
            // VTE splits OSC parameters on semicolons, including those inside JSON strings.
            let payload = match tail {
                [single] => Cow::Borrowed(*single),
                fields => Cow::Owned(fields.join(&b';')),
            };
            serde_json::from_slice::<Value>(&payload).ok()
        };
        let action = match *op {
            b"A" => Action::Prompt,
            b"M" if genie => {
                let Some(data) = json() else { return };
                Action::Shell(
                    data["shell"].as_str().unwrap_or("").to_owned(),
                    data["promptreplace"].as_bool().unwrap_or(false),
                )
            }
            b"I" if genie => Action::Input(json().and_then(|data| {
                let source = data["buf64"].as_str()?;
                let bytes = base64::engine::general_purpose::STANDARD
                    .decode(source)
                    .ok()?;
                let text = String::from_utf8(bytes).ok()?;
                let cursor = usize::try_from(data["cur"].as_u64()?).ok()?;
                (cursor <= text.chars().count()).then_some(Input { text, cursor })
            })),
            b"C" => {
                let text = json().and_then(|data| {
                    let encoded = data["cmd64"].as_str()?;
                    let size = (encoded.len() * 3).div_ceil(4);
                    if size > 8192 {
                        return Some(format!("# command too large ({size} bytes)"));
                    }
                    let encoded = if encoded.bytes().any(|b| b.is_ascii_whitespace()) {
                        Cow::Owned(
                            encoded
                                .bytes()
                                .filter(|b| !b.is_ascii_whitespace())
                                .collect(),
                        )
                    } else {
                        Cow::Borrowed(encoded.as_bytes())
                    };
                    let bytes = base64::engine::general_purpose::STANDARD
                        .decode(encoded)
                        .ok()?;
                    String::from_utf8(bytes).ok()
                });
                Action::Start(text.unwrap_or_default())
            }
            b"D" => {
                let code = if genie {
                    json().and_then(|data| i32::try_from(data["exitcode"].as_i64()?).ok())
                } else {
                    tail.first()
                        .and_then(|field| std::str::from_utf8(field).ok())
                        .and_then(|s| s.parse().ok())
                };
                Action::Finish(code)
            }
            b"R" if genie => Action::Restart,
            _ => return,
        };
        self.event = Some(Mark { genie, action });
    }

    fn terminated(&self) -> bool {
        self.event.is_some()
    }
}

struct Block {
    streamid: String,
    anchor: Weak<CellExtra>,
    last_input: Option<Weak<CellExtra>>,
    text: String,
    exitcode: Option<i32>,
    running: bool,
    started: u64,
    directory: String,
}

#[derive(Clone, Serialize)]
pub struct Input {
    text: String,
    cursor: usize,
}

#[derive(Clone, Serialize)]
pub struct Command {
    streamid: String,
    pub row: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outputrow: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub endrow: Option<i32>,
    pub text: String,
    pub exitcode: Option<i32>,
    pub running: bool,
    pub started: u64,
    pub directory: String,
}

impl Block {
    fn snapshot(&self, row: i32) -> Command {
        Command {
            streamid: self.streamid.clone(),
            row,
            outputrow: None,
            endrow: None,
            text: self.text.clone(),
            exitcode: self.exitcode,
            running: self.running,
            started: self.started,
            directory: self.directory.clone(),
        }
    }
}

#[derive(Default)]
pub(super) struct CommandTracker {
    pub offset: u64,
    pub epoch: u64,
    pub prompts: u64,
    blocks: VecDeque<Block>,
    prompt: Option<Weak<CellExtra>>,
    await_glyph: bool,
    genie_seen: bool,
    pub atprompt: bool,
    pub replace: bool,
    pub shell: String,
    pub directory: String,
    pub input: Option<Input>,
    pub finished: Vec<Command>,
}

impl CommandTracker {
    pub fn awaiting_glyph(&self) -> bool {
        self.await_glyph
    }

    fn anchor(term: &mut Term<Replies>, point: Point) -> Weak<CellExtra> {
        // The upstream grid moves/clones cells on scroll and reflow. A unique copy of the
        // cell's optional attributes follows that cell without changing its displayed content.
        let cell = &mut term.grid_mut()[point];
        let extra = Arc::new(cell.extra.as_deref().cloned().unwrap_or_default());
        let anchor = Arc::downgrade(&extra);
        cell.extra = Some(extra);
        anchor
    }

    pub fn apply(&mut self, mark: Mark, term: &mut Term<Replies>) {
        if matches!(mark.action, Action::Restart) {
            if term.mode().contains(TermMode::ALT_SCREEN) {
                term.swap_alt();
            }
            if let Some(block) = self.blocks.back_mut() {
                block.running = false;
            }
            self.prompt = None;
            self.await_glyph = false;
            self.genie_seen = true;
            self.atprompt = false;
            self.input = None;
            return;
        }
        if term.mode().contains(TermMode::ALT_SCREEN) {
            self.await_glyph = false;
            return;
        }
        if matches!(mark.action, Action::Glyph) {
            let cursor = &term.grid().cursor;
            let mut point = cursor.point;
            if !cursor.input_needs_wrap && point.column.0 > 0 {
                point.column.0 -= 1;
            }
            if term.grid()[point].flags.contains(Flags::WIDE_CHAR_SPACER) && point.column.0 > 0 {
                point.column.0 -= 1;
            }
            self.prompt = Some(Self::anchor(term, point));
            self.await_glyph = false;
            return;
        }
        if self.genie_seen && !mark.genie && !matches!(mark.action, Action::Directory(_)) {
            return;
        }
        self.genie_seen |= mark.genie;
        match mark.action {
            Action::Directory(uri) => self.directory = uri,
            Action::Shell(name, replace) => {
                self.shell = name;
                self.replace = replace;
            }
            Action::Input(input) => self.input = input,
            Action::Prompt => {
                self.prompts += 1;
                self.atprompt = true;
                self.input = Some(Input {
                    text: String::new(),
                    cursor: 0,
                });
                if let Some(last) = self.blocks.back_mut() {
                    last.running = false;
                }
                self.prompt = None;
                self.await_glyph = true;
            }
            Action::Start(text) => {
                self.atprompt = false;
                self.input = None;
                self.await_glyph = false;
                let anchor = self
                    .prompt
                    .take()
                    .filter(|a| a.strong_count() != 0)
                    .unwrap_or_else(|| {
                        let now = term.grid().cursor.point;
                        let mut line = if now.column.0 == 0 {
                            (now.line - 1i32).max(term.topmost_line())
                        } else {
                            now.line
                        };
                        // ZLE/readline can redraw the prompt, replacing the original marked
                        // cell. Recover the beginning of the logical command after a soft wrap.
                        while line > term.topmost_line()
                            && term.grid()[line - 1i32][term.last_column()]
                                .flags
                                .contains(Flags::WRAPLINE)
                        {
                            line -= 1;
                        }
                        let column = term.grid()[line][..]
                            .iter()
                            .position(|cell| cell.c != ' ')
                            .unwrap_or(0);
                        Self::anchor(term, Point::new(line, Column(column)))
                    });
                if self.blocks.len() == 500 {
                    self.blocks.pop_front();
                }
                // Shell preexec arrives after the command newline. Attach to the last
                // input glyph, not the blank output cell about to be overwritten.
                let cursor = term.grid().cursor.point;
                let last_input = if cursor.column.0 == 0 && cursor.line > term.topmost_line() {
                    let row = cursor.line - 1i32;
                    let column = term.grid()[row][..]
                        .iter()
                        .rposition(|cell| {
                            cell.c != ' ' && !cell.flags.contains(Flags::WIDE_CHAR_SPACER)
                        })
                        .unwrap_or(0);
                    let point = Point::new(row, Column(column));
                    let same = term.grid()[point]
                        .extra
                        .as_ref()
                        .is_some_and(|extra| Arc::as_ptr(extra) == anchor.as_ptr());
                    Some(if same {
                        anchor.clone()
                    } else {
                        Self::anchor(term, point)
                    })
                } else {
                    None
                };
                let now = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_millis() as u64;
                let started = now.max(self.blocks.back().map_or(0, |last| last.started + 1));
                self.blocks.push_back(Block {
                    streamid: format!("{}:{}", self.epoch, self.offset),
                    started,
                    directory: self.directory.clone(),
                    anchor,
                    last_input,
                    text,
                    exitcode: None,
                    running: true,
                });
            }
            Action::Finish(code) => {
                if let Some(block) = self.blocks.back_mut().filter(|b| b.running) {
                    block.exitcode = code;
                    block.running = false;
                    if self.finished.len() >= 500 {
                        self.finished.drain(..250);
                    }
                    self.finished.push(block.snapshot(-1));
                }
            }
            Action::Glyph | Action::Restart => unreachable!(),
        }
    }

    pub fn retained(&self, term: &Term<Replies>) -> Vec<Command> {
        let positions = self.positions(term, term.topmost_line().0, term.screen_lines() as i32);
        // Only tools need precise ranges. Avoid extra scans on every visible frame.
        let contains = |row: i32, anchor: &Weak<CellExtra>| {
            term.grid()[Line(row)][..].iter().any(|cell| {
                cell.extra
                    .as_ref()
                    .is_some_and(|extra| Arc::as_ptr(extra) == anchor.as_ptr())
            })
        };
        let cursor = term.grid().cursor.point.line.0;
        let mut end = cursor + 1;
        if self.atprompt {
            end = cursor;
            if let Some(anchor) = &self.prompt {
                if anchor.strong_count() != 0 {
                    end = (term.topmost_line().0..=cursor)
                        .rev()
                        .find(|row| contains(*row, anchor))
                        .unwrap_or(cursor);
                }
            }
            while end > term.topmost_line().0
                && term.grid()[Line(end - 1)][term.last_column()]
                    .flags
                    .contains(Flags::WRAPLINE)
            {
                end -= 1;
            }
        }
        positions
            .iter()
            .enumerate()
            .map(|(idx, &(row, i))| {
                let block = &self.blocks[i];
                let mut command = block.snapshot(row);
                let limit = positions.get(idx + 1).map_or(end, |p| p.0).max(row + 1);
                let mut last = block
                    .last_input
                    .as_ref()
                    .filter(|a| a.strong_count() != 0)
                    .and_then(|a| (row..limit).find(|r| contains(*r, a)))
                    .unwrap_or(row);
                while last + 1 < limit
                    && term.grid()[Line(last)][term.last_column()]
                        .flags
                        .contains(Flags::WRAPLINE)
                {
                    last += 1;
                }
                command.outputrow = Some(last + 1);
                command.endrow = Some(limit);
                command
            })
            .collect()
    }

    fn positions(&self, term: &Term<Replies>, from: i32, to: i32) -> Vec<(i32, usize)> {
        if self.blocks.is_empty() || term.mode().contains(TermMode::ALT_SCREEN) {
            return Vec::new();
        }
        let mut anchors: HashMap<_, _> = self
            .blocks
            .iter()
            .enumerate()
            .filter(|(_, b)| b.anchor.strong_count() != 0)
            .map(|(i, b)| (b.anchor.as_ptr(), i))
            .collect();
        let mut positions = Vec::new();
        for line in from..to {
            if anchors.is_empty() {
                break;
            }
            for cell in &term.grid()[Line(line)][..] {
                let Some(extra) = &cell.extra else { continue };
                if let Some(i) = anchors.remove(&Arc::as_ptr(extra)) {
                    positions.push((line, i));
                }
            }
        }
        positions
    }

    pub fn visible(&self, term: &Term<Replies>) -> (Vec<Command>, Option<Command>) {
        let top = -(term.grid().display_offset() as i32);
        let visible = self.positions(term, top, top + term.screen_lines() as i32);
        let last = self.blocks.len().checked_sub(1);
        let mut latest_row = -1;
        let commands = visible
            .into_iter()
            .map(|(line, i)| {
                let row = line - top;
                if Some(i) == last {
                    latest_row = row;
                }
                self.blocks[i].snapshot(row)
            })
            .collect();
        (commands, self.blocks.back().map(|b| b.snapshot(latest_row)))
    }

    pub fn jump(&self, term: &mut Term<Replies>, direction: i32) {
        let top = -(term.grid().display_offset() as i32);
        let rows = self.positions(term, term.topmost_line().0, term.screen_lines() as i32);
        let line = if direction < 0 {
            rows.iter().rev().find(|(line, _)| *line < top)
        } else {
            rows.iter().find(|(line, _)| *line > top)
        };
        if let Some((line, _)) = line {
            term.scroll_display(Scroll::Delta(top - *line));
        } else if direction > 0 {
            term.scroll_display(Scroll::Bottom);
        }
    }
}
