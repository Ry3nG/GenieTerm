// Copyright 2026, GenieTerm. Apache-2.0.

use super::Engine;

#[test]
fn grid_decodes_split_utf8_and_reports_cursor_after_the_bytes() {
    let mut term = Engine::new(10, 3);
    let mut reply = Vec::new();
    for &b in "a中e\u{301}\x1b[6n".as_bytes() {
        reply.extend(term.feed(&[b]));
    }
    assert_eq!(reply, b"\x1b[1;5R");
    let snap = term.snapshot();
    let cells = &snap.lines[0];
    assert_eq!(
        (cells[1].col, cells[1].width, cells[1].text.as_str()),
        (1, 2, "中")
    );
    assert_eq!((cells[2].col, cells[2].text.as_str()), (3, "e\u{301}"));
    assert_eq!(term.text_range(0, 3, 0, 1), "中");
    assert_eq!(term.text_range(0, 1, 0, 1), "");
}

#[test]
fn styles_palette_and_main_and_alternate_grids() {
    let mut term = Engine::new(10, 3);
    term.feed(b"\x1b]4;3;rgb:ff/00/80\x07\x1b[1;3;4;33;48;2;4;8;16;7mX");
    let json = serde_json::to_value(term.snapshot()).unwrap();
    let run = &json["lines"][0][0];
    assert_eq!(run["fg"], 0x040810);
    assert_eq!(run["bg"], 0xff0080);
    assert_eq!(run["bold"], true);
    assert_eq!(run["italic"], true);
    assert_eq!(run["underline"], true);
    term.feed(b"\x1b[?1049h\x1b[?1h\x1b[?25l\x1b[?2004h\x1b[HALT");
    let snap = term.snapshot();
    assert!(snap.appcursor && snap.bracketedpaste && snap.altscreen && !snap.cursor.visible);
    assert_eq!(term.text_range(0, 0, 0, 3), "ALT");
    term.feed(b"\x1b[?1049l\x1b[?1l\x1b[?25h\x1b[?2004l");
    let snap = term.snapshot();
    assert!(!snap.appcursor && !snap.bracketedpaste && !snap.altscreen && snap.cursor.visible);
    assert_eq!(term.text_range(0, 0, 0, 1), "X");
}

#[test]
fn selection_joins_soft_wraps_and_keeps_hard_breaks_and_offscreen_text() {
    let mut term = Engine::new(4, 2);
    term.feed(b"abcde\r\nxy\r\nzz");
    assert_eq!(term.text_range(-2, 0, 1, 2), "abcde\nxy\nzz");
    term.scroll(2);
    assert_eq!(term.text_range(0, 0, 3, 2), "abcde\nxy\nzz");
    term.resize(8, 4);
    assert!(term.text_range(-10, 0, 10, 8).contains("abcde\nxy\nzz"));
}

#[test]
fn find_cells_with_wraps_cjk_literals_and_multiple_hits() {
    let mut term = Engine::new(8, 5);
    term.feed("A. a. 中文!\r\nAX".as_bytes());
    assert_eq!(term.find("a.", 0, 0, false), Some([0, 0, 0, 2]));
    assert_eq!(term.find("A.", 0, 2, false), Some([0, 3, 0, 5]));
    assert_eq!(term.find("A.", 0, 5, false), Some([0, 0, 0, 2]));
    assert_eq!(term.find("a.", 0, -1, true), Some([0, 3, 0, 5]));
    assert_eq!(term.find("中文", 0, 0, false), Some([0, 6, 1, 2]));
    assert_eq!(term.find(".*", 0, 0, false), None);
    assert_eq!(term.find("", 0, 0, false), None);
}

#[test]
fn output_excludes_multiline_input_and_next_prompt_after_reflow() {
    let mut term = Engine::new(9, 5);
    term.feed(b"\x1b]16162;A\x07$ long command\r\n> more input\r\n\x1b]16162;C;{\"cmd64\":\"aGk=\"}\x07failed!\r\n\x1b]16162;D;{\"exitcode\":127}\x07\x1b]16162;A\x07status\r\n$ next");
    for width in [9, 7, 14] {
        term.resize(width, 5);
        let mark = &term.retained_commands()[0];
        assert!(mark.outputrow.unwrap() > mark.row + 1);
        assert_eq!(mark.endrow.unwrap(), mark.outputrow.unwrap() + 1);
        assert_eq!(
            term.text_range(
                mark.outputrow.unwrap(),
                0,
                mark.endrow.unwrap() - 1,
                i32::from(width)
            )
            .trim(),
            "failed!"
        );
    }
}

#[test]
fn command_marker_tracks_retained_text_across_scroll_and_reflow() {
    let mut term = Engine::new(10, 3);
    for byte in b"\x1b]16162;A\x07$ command\r\n\x1b]16162;C;{\"cmd64\":\"Y29tbWFuZA==\"}\x1b\\out\r\n\x1b]16162;D;{\"exitcode\":3}\x07" {
        term.feed(&[*byte]);
    }
    let snap = term.snapshot();
    assert_eq!(snap.commands.len(), 1);
    let block = &snap.commands[0];
    assert_eq!(
        (
            block.row,
            block.text.as_str(),
            block.exitcode,
            block.running
        ),
        (0, "command", Some(3), false)
    );
    term.feed(b"tail\r\nmore\r\nnew\r\n");
    assert!(term.snapshot().commands.is_empty());
    term.jump_command(-1);
    assert_eq!(term.snapshot().commands[0].row, 0);
    term.jump_command(1);
    assert_eq!(term.snapshot().offset, 0);
    term.resize(5, 3);
    term.scroll(i32::MAX);
    assert_eq!(term.snapshot().commands[0].row, 0);
    term.scroll(i32::MIN);
    term.feed(&b"a\r\n".repeat(2010));
    term.scroll(i32::MAX);
    assert!(term.snapshot().commands.is_empty());
}

#[test]
fn empty_prompts_and_noncommand_escapes_do_not_add_blocks() {
    let mut term = Engine::new(20, 5);
    term.feed(b"\x1b]16162;A\x07$ \r\n\x1b]16162;A\x07$ valid\r\n\x1b]16162;C;{\"cmd64\":\"dmFsaWQ=\"}\x07");
    term.feed(
        b"\x1b]16162;I;{\"buf64\":\"\"}\x07\x1b]133;D;7\x07\x1b]16162;D;{\"exitcode\":0}\x07",
    );
    let snap = term.snapshot();
    assert_eq!(snap.commands.len(), 1);
    assert_eq!(snap.latest.unwrap().exitcode, Some(0));
    term.feed(b"\x1b[?1049h");
    assert!(term.snapshot().commands.is_empty());
    term.feed(b"\x1b]16162;A\x07bad\x1b]16162;C\x07\x1b[?1049l");
    assert_eq!(term.snapshot().commands.len(), 1);
}

#[test]
fn fragmented_json_and_redrawn_wrapped_prompt_keep_the_original_command_row() {
    use base64::Engine as _;
    let mut term = Engine::new(7, 5);
    let command = "printf '学习;成功'";
    let encoded = base64::engine::general_purpose::STANDARD.encode(command);
    let payload = format!(
        "\x1b]16162;A\x07\x1b[32m  文>\x1b[0m\r\x1b[2K  文> abcdefghijk\r\n\x1b]16162;C;{{\"path\":\"学;习\",\"cmd64\":\"{} {}\"}}\x1b\\",
        &encoded[..8], &encoded[8..]
    );
    for fragment in payload.as_bytes().chunks(3) {
        term.feed(fragment);
    }
    let snap = term.snapshot();
    assert_eq!(snap.commands[0].row, 0);
    assert_eq!(snap.commands[0].text, command);
    assert!(snap.commands[0].running);
    term.feed(b"\x1b[?1049h\x1b]16162;D;{\"exitcode\":99}\x07alt\x1b[?1049l\x1b]16162;D;{\"exitcode\":7}\x07");
    assert_eq!(term.snapshot().commands[0].exitcode, Some(7));
    assert!(term.text_range(0, 0, 3, 0).contains("文> abcdefghijk"));
}

#[test]
fn shell_restart_ends_running_command_and_restores_main_screen() {
    let mut term = Engine::new(10, 3);
    term.feed(
        b"\x1b]16162;A\x07$ vim\r\n\x1b]16162;C;{\"cmd64\":\"dmlt\"}\x07\x1b[?1049h\x1b[Hvim",
    );
    term.feed(b"\x1b]16162;R\x07");
    let snap = term.snapshot();
    assert!(!snap.altscreen);
    assert!(!snap.commands[0].running);
    assert_eq!(snap.commands[0].text, "vim");
    assert_eq!(snap.commands[0].exitcode, None);
    assert_eq!(term.text_range(0, 0, 0, 5), "$ vim");
}

#[test]
fn replay_keeps_options_and_command_positions_across_chunk_boundaries() {
    let mut engine = Engine::new(16, 3);
    let stream = b"\x1b]16162;A\x07$ pwd\r\n\x1b]16162;C;{\"cmd64\":\"cHdk\"}\x07/tmp\r\n\x1b]16162;D;{\"exitcode\":0}\x07";
    engine.configure(5, [0x123456; 18]);
    engine.set_position(2, 600);
    engine.feed(stream);
    let first = serde_json::to_value(engine.snapshot()).unwrap();
    engine.reset(16, 3);
    engine.set_position(2, 600);
    for chunk in stream.chunks(3) {
        engine.feed(chunk);
    }
    let replay = serde_json::to_value(engine.snapshot()).unwrap();
    assert_eq!(first["latest"]["streamid"], replay["latest"]["streamid"]);
    assert_eq!(replay["foreground"], 0x123456);
    engine.feed(b"\x1b]8;;https://example.org\x07link\x1b]8;;\x07");
    assert_eq!(
        engine.hyperlink(2, 0).as_deref(),
        Some("https://example.org")
    );
    engine.feed(b"\x1b[?1000h\x1b[?1006h\x07\x1b]52;c;YWJj\x07");
    assert!(engine.snapshot().sgrmouse && engine.snapshot().mouse && engine.bell);
    assert_eq!(engine.clipboard.as_deref(), Some("abc"));
    engine.feed(&b"\r\n".repeat(50));
    assert_eq!(engine.snapshot().history, 5);
    engine.reset(5, 2);
    engine.feed("ab中文xyz\r\nlast".as_bytes());
    assert_eq!(engine.search("中文X", -5, 2), vec![[-1, 0]]);
}

#[test]
fn underline_styles_kitty_keyboard_titles_block_selection_and_clear_scrollback() {
    let mut term = Engine::new(10, 4);
    term.feed(b"\x1b]2;nvim src/main.rs\x07\x1b[4:3;58:2::255:85:85merr\x1b[0m\r\n");
    term.feed(b"\x1b[>1u");
    let json = serde_json::to_value(term.snapshot()).unwrap();
    let run = &json["lines"][0][0];
    assert_eq!(run["underline"], true);
    assert_eq!(run["underlinestyle"], 3);
    assert_eq!(run["underlinecolor"], 0xff5555);
    assert_eq!(json["kittykeyboard"], 1);
    assert_eq!(json["title"], "nvim src/main.rs");

    term.feed(b"\x1b[<u");
    assert_eq!(term.snapshot().kittykeyboard, 0);

    // Wide cursor width when positioned on a CJK cell.
    term.feed("中\x1b[2D".as_bytes());
    assert!(term.snapshot().cursor.wide);

    // Rectangular block selection across multiple rows.
    term.reset(8, 4);
    term.feed(b"123456\r\nabcdef\r\nABCDEF");
    assert_eq!(term.text_block(0, 1, 2, 4), "234\nbcd\nBCD");

    // Soft-wrapped logical line bounds for triple-click selection.
    term.reset(4, 3);
    term.feed(b"abcdef\r\nxy");
    assert_eq!(term.wrapped_bounds(0), [0, 1]);
    assert_eq!(term.wrapped_bounds(1), [0, 1]);
    assert_eq!(term.wrapped_bounds(2), [2, 2]);

    // Clear scrollback retains visible screen and drops scrollback history.
    term.feed(&b"line\r\n".repeat(20));
    assert!(term.snapshot().history > 0);
    term.clear_scrollback();
    assert_eq!(term.snapshot().history, 0);
    assert_eq!(term.snapshot().offset, 0);
}
