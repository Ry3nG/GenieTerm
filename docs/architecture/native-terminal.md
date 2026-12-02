<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Native macOS terminal

GenieTerm Native is a separately installable local terminal. A Swift AppKit window draws the grid, Rust runs the Alacritty terminal engine and tracks GenieTerm command markers, and the existing Go `genie jobmanager` owns each shell PTY. It has its own bundle ID and keeps each tab's scrollback in memory.

## Build and use

On a Mac with Xcode command-line tools, stable Rust, Node.js and Task, run:

```sh
task native:run
task native:test
```

The first command builds and opens `native/target/GenieTerm Native.app`. The build uses the matching helper in `dist/bin` or the installed release in `/Applications/GenieTerm.app`. With neither available it builds the helper using the project's Go toolchain. Set `GENIETERM_NATIVE_HELPER` to use a specific local binary. The app targets macOS 12 and later. Local performance measurements use Apple silicon.

| Action | Control |
| --- | --- |
| Open or close a shell tab | ⌘T or ⌘W |
| Switch tabs | Click the tab selector, or use ⌘⇧[ and ⌘⇧] |
| Read earlier output | Scroll with a trackpad or mouse wheel |
| Jump to a command | ⌘↑ or ⌘↓ |
| Copy a range | Drag to select, then ⌘C |
| Paste at the prompt | ⌘V, with bracketed paste when the application requests it |

The window supports Unicode text composition through AppKit, wide characters, ANSI colors, alternate-screen applications and PTY resize. The command gutter and window title expose command state and exit status. zsh and bash use GenieTerm's shell integration scripts. Normal tab close and application quit tear down the local session. The backend uses ephemeral credentials, so a hard application crash can leave a job manager behind with no reconnect action.

## Data path and feature coverage

Each tab opens an authenticated Unix socket to its own packaged Go helper. Rust acknowledges contiguous PTY bytes after applying them to the grid. On input it sequences writes and retries explicit queue-full responses. All tabs share one AppKit window. The selected terminal view is attached to the window and draws a snapshot of the visible grid, while background shells continue to update their Rust grids. A tab retains up to 2,000 grid rows of scrollback and 500 tracked commands. A command can be revisited while its prompt is still in the grid.

The prototype covers interactive local shells. The shipping app also provides durable SSH, persistent output replay, workspaces and tiling, Files, editor and browser blocks, completion and Command AI. Those features still use the shipping application. Mouse-driven terminal applications need terminal mouse reporting, which is also outside the current native implementation.

## Reproduce the comparison

Use the same Mac, a logged-in desktop and release builds of both apps. The driver uses Accessibility access to place both windows on the main display and verifies the window bounds. The frame test additionally needs macOS 14 or later, screen recording and event-posting access for the runner. Install the repository's Node dependencies for the Electron driver.

```sh
task native:build
xcrun swiftc -O -parse-as-library native/tests/pixels.swift -o native/target/pixels
node native/tests/benchmark.mjs \
  --native 'native/target/GenieTerm Native.app' \
  --electron /Applications/GenieTerm.app \
  --pixels native/target/pixels --tabs 1,10 --runs 3 \
  --out artifacts/native-terminal-prototype/comparison.json
```

Each run launches a fresh app and an isolated zsh configuration. Only the active tab runs the foreground workload. Every other tab has its own idle shell. The driver closes its Electron debugging connection before sampling.

- **Idle memory** sums macOS physical footprint across the app and its descendants, including helpers and shells, 15 seconds after placing the window. This allows the shipping app's ten-second timer to release hidden WebGL contexts.
- **Output latency** measures writing 200,000 numbered CRLF lines through the PTY until a cursor-position query receives a reply. Each run contains five batches. This measures the terminal's processing of preceding bytes.
- **Output CPU** sums user and system CPU time for processes present in the app tree both before and after the five batches. This excludes the transient Python producer, external probe and WindowServer. The final snapshot follows a 300 ms settling period.
- **Key to visible frame** starts when a synthetic key is posted to the target app and ends at the WindowServer timestamp of the frame that first shows the foreground application's response. The probe checks 25 color changes per run. This includes terminal input, shell PTY I/O and application painting. Physical keyboard and monitor latencies are outside this measurement.

The stable local path persists a circular terminal file, publishes block-file events, and feeds xterm.js. The native path retains scrollback in memory. Both use 2,000 grid rows by default. The comparison therefore measures the cost of the two implemented paths as a whole. It cannot isolate the contribution of Rust, the GUI runtime or output persistence.

## Where Rust fits in the shipping app

| Module | What the code and the benchmark support |
| --- | --- |
| Terminal grid, ANSI parsing and command anchors | The native app exercises these on real PTY traffic. These components can be used together behind the Rust API. |
| Output storage, replay and SSH sessions | The next comparison should attach the native UI to the existing persisted stream and exercise disconnect, reconnect and replay. The shipping implementation owns file offsets, retention and job identity in `pkg/filestore` and `pkg/jobcontroller`. Matching those semantics would show how much of the measured gain survives feature parity. |
| Local and remote Files | The Go copy path already streams data and recursively enumerates directories. Measure metadata round trips on a directory of small remote files separately from single-file throughput before choosing a language for this path. See `pkg/remote/fileshare`. |
| Workspace, editor, previews and embedded browser | These features currently own React, Monaco or webview state. The terminal benchmark measures none of their workloads. Mount one of each in a representative workspace and measure the incremental memory cost before designing a native replacement. |
| Command AI, completion, host status and forwarding | Time local computation separately from provider responses, remote RPCs and network I/O. The existing Go services can serve a second frontend. This prototype supplies no performance estimate for rewriting them. |
