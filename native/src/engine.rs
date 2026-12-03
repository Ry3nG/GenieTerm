// Copyright 2026, GenieTerm. Apache-2.0.

mod commands;
mod render;
#[cfg(test)]
mod tests;

use std::sync::{Arc, Mutex};
use std::time::Instant;

use alacritty_terminal::event::{Event, EventListener, WindowSize};
use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Column, Direction, Line, Point, Side};
use alacritty_terminal::term::search::RegexSearch;
use alacritty_terminal::term::{Config, Term};
use alacritty_terminal::vte::{ansi, Parser};
use commands::{CommandTracker, Observer};
pub use render::Snapshot;

#[derive(Clone, Default)]
struct Replies(Arc<Mutex<Vec<Event>>>);

impl EventListener for Replies {
    fn send_event(&self, event: Event) {
        if matches!(
            event,
            Event::PtyWrite(_)
                | Event::ColorRequest(..)
                | Event::TextAreaSizeRequest(_)
                | Event::Bell
                | Event::ClipboardStore(..)
                | Event::Title(_)
                | Event::ResetTitle
        ) {
            self.0.lock().unwrap().push(event);
        }
    }
}

struct Size {
    cols: usize,
    rows: usize,
}

impl Size {
    fn new(cols: u16, rows: u16) -> Self {
        Self {
            cols: usize::from(cols.max(2)),
            rows: usize::from(rows.max(1)),
        }
    }
}

impl Dimensions for Size {
    fn total_lines(&self) -> usize {
        self.rows
    }
    fn screen_lines(&self) -> usize {
        self.rows
    }
    fn columns(&self) -> usize {
        self.cols
    }
}

pub struct Engine {
    theme: [u32; 18],
    history: usize,
    pub bell: bool,
    pub clipboard: Option<String>,
    pub title: String,
    term: Term<Replies>,
    parser: ansi::Processor,
    observer_parser: Parser,
    commands: CommandTracker,
    replies: Replies,
}

impl Engine {
    pub fn new(cols: u16, rows: u16) -> Self {
        let replies = Replies::default();
        let config = Config {
            scrolling_history: 2000,
            kitty_keyboard: true,
            ..Config::default()
        };
        Self {
            term: Term::new(config, &Size::new(cols, rows), replies.clone()),
            history: 2000,
            theme: [u32::MAX; 18],
            bell: false,
            clipboard: None,
            title: String::new(),
            parser: ansi::Processor::new(),
            observer_parser: Parser::new(),
            commands: CommandTracker::default(),
            replies,
        }
    }

    pub fn configure(&mut self, history: usize, theme: [u32; 18]) {
        self.theme = theme;
        if self.history != history {
            self.history = history;
            self.term.set_options(Config {
                scrolling_history: history,
                kitty_keyboard: true,
                ..Config::default()
            });
        }
    }

    pub fn reset(&mut self, cols: u16, rows: u16) {
        let (history, theme) = (self.history, self.theme);
        *self = Self::new(cols, rows);
        self.configure(history, theme);
    }

    pub fn sync_deadline(&self) -> Option<Instant> {
        self.parser.sync_timeout().sync_timeout()
    }

    pub fn set_position(&mut self, epoch: u64, offset: u64) {
        self.commands.epoch = epoch;
        self.commands.offset = offset;
    }

    pub fn feed(&mut self, mut bytes: &[u8]) -> Vec<u8> {
        if self
            .sync_deadline()
            .is_some_and(|deadline| deadline <= Instant::now())
        {
            self.parser.stop_sync(&mut self.term);
        }
        while !bytes.is_empty() {
            let awaiting_glyph = self.commands.awaiting_glyph();
            // The first prompt glyph gives the shell marker an anchor that follows grid reflow.
            let slice = if awaiting_glyph { &bytes[..1] } else { bytes };
            let mut observer = Observer::new(awaiting_glyph);
            let count = self
                .observer_parser
                .advance_until_terminated(&mut observer, slice);
            self.parser.advance(&mut self.term, &slice[..count]);
            self.commands.offset += count as u64;
            if let Some(event) = observer.event {
                self.commands.apply(event, &mut self.term);
            }
            bytes = &bytes[count..];
        }
        let mut reply = Vec::new();
        for event in self.replies.0.lock().unwrap().drain(..) {
            let text = match event {
                Event::PtyWrite(text) => text,
                Event::Bell => {
                    self.bell = true;
                    continue;
                }
                Event::ClipboardStore(_, text) => {
                    self.clipboard = Some(text);
                    continue;
                }
                Event::Title(text) => {
                    self.title = text
                        .chars()
                        .filter(|c| !c.is_control())
                        .take(256)
                        .collect();
                    continue;
                }
                Event::ResetTitle => {
                    self.title.clear();
                    continue;
                }
                Event::ColorRequest(index, format) => {
                    format(render::rgb(render::palette(&self.term, &self.theme, index)))
                }
                Event::TextAreaSizeRequest(format) => format(WindowSize {
                    num_cols: self.term.columns() as u16,
                    num_lines: self.term.screen_lines() as u16,
                    cell_width: 0,
                    cell_height: 0,
                }),
                _ => continue,
            };
            reply.extend_from_slice(text.as_bytes());
        }
        reply
    }

    pub fn resize(&mut self, cols: u16, rows: u16) {
        self.term.resize(Size::new(cols, rows));
    }

    pub fn scroll(&mut self, delta: i32) {
        let history = self.term.history_size() as i32;
        self.term
            .scroll_display(Scroll::Delta(delta.clamp(-history, history)));
    }

    pub fn clear_scrollback(&mut self) {
        use alacritty_terminal::vte::ansi::Handler;
        self.term.clear_screen(ansi::ClearMode::Saved);
        self.term.scroll_display(Scroll::Bottom);
    }

    pub fn text_block(&self, start_row: i32, start_col: i32, end_row: i32, end_col: i32) -> String {
        let offset = self.term.grid().display_offset() as i32;
        let top = self.term.topmost_line().0;
        let bottom = self.term.screen_lines() as i32 - 1;
        let cols = self.term.columns() as i32;
        let r0 = (start_row - offset).clamp(top, bottom);
        let r1 = (end_row - offset).clamp(top, bottom);
        let (first_row, last_row) = (r0.min(r1), r0.max(r1));
        let (c0, c1) = (start_col.clamp(0, cols), end_col.clamp(0, cols));
        let (first_col, last_col) = (c0.min(c1), c0.max(c1));
        if first_col == last_col {
            return String::new();
        }
        let mut lines = Vec::with_capacity((last_row - first_row + 1) as usize);
        let grid = self.term.grid();
        for row in first_row..=last_row {
            let cells = &grid[Line(row)];
            let mut row_first = first_col as usize;
            let mut row_last = (last_col - 1) as usize;
            if row_first > 0
                && cells[Column(row_first)]
                    .flags
                    .contains(alacritty_terminal::term::cell::Flags::WIDE_CHAR_SPACER)
            {
                row_first -= 1;
            }
            if row_last + 1 < cols as usize
                && cells[Column(row_last)]
                    .flags
                    .contains(alacritty_terminal::term::cell::Flags::WIDE_CHAR)
            {
                row_last += 1;
            }
            let line = self.term.bounds_to_string(
                Point::new(Line(row), Column(row_first)),
                Point::new(Line(row), Column(row_last)),
            );
            lines.push(line.trim_end().to_owned());
        }
        lines.join("\n")
    }

    pub fn wrapped_bounds(&self, row: i32) -> [i32; 2] {
        let top = self.term.topmost_line().0;
        let bottom = self.term.screen_lines() as i32 - 1;
        let clamped = row.clamp(top, bottom);
        let last_col = self.term.last_column();
        let mut first = clamped;
        while first > top
            && self.term.grid()[Line(first - 1)][last_col]
                .flags
                .contains(alacritty_terminal::term::cell::Flags::WRAPLINE)
        {
            first -= 1;
        }
        let mut last = clamped;
        while last < bottom
            && self.term.grid()[Line(last)][last_col]
                .flags
                .contains(alacritty_terminal::term::cell::Flags::WRAPLINE)
        {
            last += 1;
        }
        [first, last]
    }

    pub fn jump_command(&mut self, direction: i32) {
        self.commands.jump(&mut self.term, direction);
    }

    pub fn hyperlink(&self, row: i32, col: u16) -> Option<String> {
        if row < self.term.topmost_line().0
            || row >= self.term.screen_lines() as i32
            || col as usize >= self.term.columns()
        {
            return None;
        }
        let cell = &self.term.grid()[Point::new(Line(row), Column(col as usize))];
        cell.hyperlink().map(|link| link.uri().to_owned())
    }

    pub fn text_range(&self, start_row: i32, start_col: i32, end_row: i32, end_col: i32) -> String {
        let offset = self.term.grid().display_offset() as i64;
        let cols = self.term.columns() as i64;
        let top = i64::from(self.term.topmost_line().0) * cols;
        let bottom = self.term.screen_lines() as i64 * cols;
        let index = |row: i32, col: i32| {
            ((i64::from(row) - offset) * cols + i64::from(col).clamp(0, cols)).clamp(top, bottom)
        };
        let a = index(start_row, start_col);
        let b = index(end_row, end_col);
        if a == b {
            return String::new();
        }
        let point = |n: i64| {
            Point::new(
                Line(n.div_euclid(cols) as i32),
                Column(n.rem_euclid(cols) as usize),
            )
        };
        self.term
            .bounds_to_string(point(a.min(b)), point(a.max(b) - 1))
    }

    // Find directly in the terminal grid. Escape the user's literal text so
    // regex operators cannot change the meaning of an ordinary search.
    pub fn find(&self, query: &str, row: i32, col: i32, backwards: bool) -> Option<[i32; 4]> {
        if query.is_empty() || query.len() > 4096 {
            return None;
        }
        let mut literal = String::from("(?i)");
        for ch in query.chars() {
            if r"\.^$|()[]{}*+?".contains(ch) {
                literal.push('\\');
            }
            literal.push(ch);
        }
        let mut regex = RegexSearch::new(&literal).ok()?;
        let top = self.term.topmost_line().0;
        let columns = self.term.columns() as i64;
        let count = self.term.total_lines() as i64 * columns;
        let pos = ((i64::from(row) - i64::from(top)) * columns + i64::from(col)).rem_euclid(count);
        let origin = Point::new(
            Line(top + (pos / columns) as i32),
            Column((pos % columns) as usize),
        );
        let (direction, side) = if backwards {
            (Direction::Left, Side::Right)
        } else {
            (Direction::Right, Side::Left)
        };
        let hit = self
            .term
            .search_next(&mut regex, origin, direction, side, None)?;
        let first = hit.start();
        let last = hit.end();
        Some([
            first.line.0,
            first.column.0 as i32,
            last.line.0,
            (last.column.0 + 1) as i32,
        ])
    }

    // Search logical lines (including soft wraps) without exporting the full grid.
    pub fn search(&self, query: &str, start: i32, end: i32) -> Vec<[i32; 2]> {
        let mut matches = Vec::new();
        if query.is_empty() {
            return matches;
        }
        let needle = query.to_lowercase();
        let end = end.min(self.term.screen_lines() as i32);
        let mut row = start.max(self.term.topmost_line().0);
        let last = self.term.last_column();
        while row < end {
            let first = row;
            while row + 1 < end
                && self.term.grid()[Line(row)][last]
                    .flags
                    .contains(alacritty_terminal::term::cell::Flags::WRAPLINE)
            {
                row += 1;
            }
            let text = self.term.bounds_to_string(
                Point::new(Line(first), Column(0)),
                Point::new(Line(row), last),
            );
            if text.to_lowercase().contains(&needle) {
                matches.push([first, row]);
            }
            row += 1;
        }
        matches
    }

    pub fn snapshot(&self) -> Snapshot {
        render::snapshot(&self.term, &self.theme, &self.commands, &self.title)
    }

    pub fn take_commands(&mut self) -> Vec<commands::Command> {
        std::mem::take(&mut self.commands.finished)
    }

    pub fn retained_commands(&self) -> Vec<commands::Command> {
        self.commands.retained(&self.term)
    }
}

#[cfg(test)]
mod block_tests {
    use super::Engine;

    #[test]
    fn text_block_expands_partial_wide_chars() {
        let mut term = Engine::new(8, 3);
        // Row 0: a(0) 中(1,2) b(3)
        // Row 1: 1(0) 2(1)    3(2) 4(3)
        term.feed("a中b\r\n1234".as_bytes());
        // Left boundary lands on WIDE_CHAR_SPACER (col 2): expands left to include '中'.
        assert_eq!(term.text_block(0, 2, 1, 4), "中b\n34");
        // Right boundary lands on WIDE_CHAR (col 1, exclusive 2): expands right to include '中'.
        assert_eq!(term.text_block(0, 0, 1, 2), "a中\n12");
    }
}
