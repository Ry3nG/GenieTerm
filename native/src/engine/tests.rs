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
