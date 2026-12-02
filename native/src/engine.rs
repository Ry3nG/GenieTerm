// Copyright 2026, GenieTerm. Apache-2.0.

mod commands;
mod render;
#[cfg(test)]
mod tests;

use std::sync::{Arc, Mutex};
use std::time::Instant;

use alacritty_terminal::event::{Event, EventListener, WindowSize};
use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Column, Line, Point};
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
            Event::PtyWrite(_) | Event::ColorRequest(..) | Event::TextAreaSizeRequest(_)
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
            ..Config::default()
        };
        Self {
            term: Term::new(config, &Size::new(cols, rows), replies.clone()),
            parser: ansi::Processor::new(),
            observer_parser: Parser::new(),
            commands: CommandTracker::default(),
            replies,
        }
    }

    pub fn sync_deadline(&self) -> Option<Instant> {
        self.parser.sync_timeout().sync_timeout()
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
            if let Some(event) = observer.event {
                self.commands.apply(event, &mut self.term);
            }
            bytes = &bytes[count..];
        }
        let mut reply = Vec::new();
        for event in self.replies.0.lock().unwrap().drain(..) {
            let text = match event {
                Event::PtyWrite(text) => text,
                Event::ColorRequest(index, format) => {
                    format(render::rgb(render::palette(&self.term, index)))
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

    pub fn jump_command(&mut self, direction: i32) {
        self.commands.jump(&mut self.term, direction);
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

    pub fn snapshot(&self) -> Snapshot {
        render::snapshot(&self.term, &self.commands)
    }
}
