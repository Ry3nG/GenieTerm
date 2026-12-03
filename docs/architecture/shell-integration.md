<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Shell integration

Shell startup scripts in `pkg/util/shellutil/shellintegration/` emit OSC 16162 sequences through the PTY. The Rust observer in `native/src/engine/commands.rs` parses the markers alongside the terminal state machine. They identify prompts, commands, input and exit status in one terminal stream.

## OSC 16162

The emitted format is:

```text
ESC ] 16162 ; command [ ; JSON ] BEL
```

`ESC` is byte `0x1b`; `BEL` is `0x07`. Command text and input buffers use base64 so quotes, newlines, and control characters do not interfere with JSON framing.

| Command | Payload fields                                                 | Meaning                                                                                      |
| ------- | -------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `A`     | None                                                           | Prompt starts; register a prompt marker and mark the shell ready                             |
| `C`     | `cmd64`                                                        | Command starts; optional base64 command text                                                 |
| `D`     | `exitcode`                                                     | Command completes; missing status remains unknown                                            |
| `M`     | `shell`, `shellversion`, `uname`, `integration`, `omz`, `comp` | Shell metadata and integration capabilities                                                  |
| `I`     | `inputempty`, `buf64`, `cur`, `len`, `toolarge`                | Input state; the Zsh integration can report the buffer and cursor for completion             |
| `R`     | None                                                           | Shell restart/reset; finalize pending command state and leave the alternate screen if active |

Fields are optional and shell integrations differ in which they emit. A typical prompt cycle is `M`, `A`, `C`, command output, `D` and the next `A`. OSC 7 reports changes to the working directory.

The native command history and output inspector use these marks to locate commands in retained scrollback. The Rust tests for this behavior live in `native/src/engine/tests.rs`.
