<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Native macOS workspace

[GenieTerm Desktop](../../README.md#install) is the recommended first install. GenieTerm Native is an optional, separately installed app for Apple silicon Macs running macOS 13 or later. It uses AppKit for the window and SwiftUI for in-window tools. Rust runs the Alacritty terminal, tracks shell commands, searches scrollback and indexes CSV tables. The Go workspace server and remote helpers use the same version and protocol as GenieTerm Desktop and manage sessions, files, connection profiles and AI requests.

## Build and open

Use a Mac with Xcode command-line tools, stable Rust, Node.js, Go and Task.

```sh
npm ci --ignore-scripts
task native:run
task native:test
```

The local build produces `native/target/GenieTerm Native.app`. Task builds the server and helpers from this checkout. The bundle includes helper payloads for macOS, Linux and Windows hosts. Run `task native:package` on Apple silicon to test the workspace with loopback SSH, archive the app and verify its contents and launch after extraction.

## Install and update

Download the native arm64 ZIP from the [latest stable release](https://github.com/Ry3nG/GenieTerm/releases/latest). Quit any running native or Preview copy before moving the extracted app to Applications. The bundle is ad-hoc signed and has no Apple notarization. Desktop and Native have independent installations and profiles. Installing Native leaves Desktop and its automatic updates in place.

Native can check for stable releases automatically. Choose Check for Updates to check manually and download the matching native ZIP. Its SHA-256 digest is verified before you replace the app yourself. After an upgrade, release highlights open once inside the workspace. Reopen them from Help → What's New.

| Action | Shortcut |
| --- | --- |
| New shell tab / window | ⌘T / ⌘⇧N |
| Close block / tab | ⌘W / ⌘⇧W |
| Previous / next tab | ⌘⇧[ / ⌘⇧] |
| Split right / below | ⌘D / ⌘⇧D |
| Zoom / broadcast input within the tab | ⌘M / ⌃⇧I |
| Command palette / SSH connections | ⌘⇧P / ⌘G |
| Complete a command / Command AI | ⌃Space / ⌘⇧Space |
| Find in scrollback / inspect output | ⌘F / use the command toolbar |
| Review AI context / insert suggestion / run | ⌘⇧I / Return / ⌘Return |
| Go back / close tool | Escape or ⌘[ / ⌘W |
| Previous / next command | ⌘⇧↑ / ⌘⇧↓ |
| Open a file path or web link | ⌘-click in the terminal |

## Workspace navigation

A failed command stays in the terminal. Choose Fix or Explain on its toolbar to send a request to the configured engine, subject to the command and output preferences. Suggestions require an explicit action to insert or run. AI and command output dock below the shell when there is room. On small splits they can cover the pane or expand to the workspace. Return to the original prompt by closing the tool. Find highlights a single match in scrollback and moves out of its way.

History and SSH open at the right edge, workspaces at the left. Settings uses the page below the tabs. Back restores the previous page. Each window owns its stack and releases it on dismissal or tab switch. The macOS app menu, contextual right-clicks, system file pickers, credential requests and destructive confirmations remain.

The widgets bar starts collapsed. Use Tools or the Workspace section in Settings to show it. Custom tools also appear in Tools when the bar is hidden. Widget definitions containing commands, scripts or other unfamiliar settings require review before opening. Local and SSH shell panes can switch connection in place. A shell with custom start commands, scripts or environment opens a new pane to avoid applying those settings to a different host.

### Keyboard and compact windows

Back restores the Command AI input and its selection after context review. Opening a tool keeps delayed terminal updates from taking keyboard focus. In the command palette and workspace lists, use the arrow keys and Return to choose a result. Find keeps the active match highlighted when the terminal resizes. Very short windows allow scrolling to reach tool actions.

Closing Settings or changing tabs in the same window and workspace keeps unapplied edits in memory. Use Apply to save or Revert to discard them. API keys are excluded from the draft and require Store Key. Files keeps the last successful location and selection when a directory request fails. Web pages offer Retry after load failures or when WebKit exits.

The window tests exercise a Chinese draft and text selection, lost focus, settings edits, compact layouts and file errors. Set `GENIETERM_NATIVE_SCREENSHOTS` to an output directory when running `task native:test` to capture the workspace in light and dark appearances. The tests use a local model fixture and loopback SSH. They do not cover real provider accounts, live input method candidate windows, VoiceOver or every split size. The memory and throughput comparison below is for build 4.

## Profile and session lifecycle

The default profile lives in `~/Library/Application Support/GenieTerm Native`. An existing Preview or 0.2.x profile is reused in place. Otherwise, first launch offers an import if a desktop workspace database is present. Quit the desktop app first. The import holds the source lock, checks both database schema versions and prepares a new profile in a temporary directory. It copies windows, workspaces, tabs, layouts, blocks, retained terminal files, command history, settings, themes, custom tools and connection definitions. It publishes the result with a directory move. Profiles with differing database versions and an existing native destination are rejected.

The copy gets a new client identity. Existing sessions belong to the original application. Imported shells start fresh and imported command blocks require an explicit Reconnect. Saved passwords and API keys require re-entry. Native secret storage encrypts the server file with a per-profile key in the login Keychain. For development, use `GENIETERM_NATIVE_HOME` for an isolated directory. `--tabs N` creates a temporary profile unless this variable is set.

One local server serves every window. The native client authenticates over loopback, subscribes to block-file events and reads missing bytes by file epoch and offset. Rust handles protocol replies for live bytes. Historical replay suppresses cursor replies, clipboard writes, notifications and duplicate history entries. Shell command locations include the offset within the file epoch, so reopening a retained command can recover its original output. Backing files have finite retention. Old imported entries may lack an exact position.

The bundled Go binaries skip response tracking for one-way packets. Previously, concurrent packets with an empty request ID could cancel each other and stall SSH file streams. To apply the fix to a host already running the same helper version, choose **Install or Update Helper** in SSH Connections. Existing job managers keep their original binary until they exit.

Only visible terminal panes draw. Others keep processing output. The tab cache releases idle terminal grids past the configured limit and reattaches them from the server on demand. Busy terminals and unsaved tools stay mounted. The local Unix-socket transport and earlier tab host remain available for regression tests.

## Feature coverage

| Module | Native path and verified coverage |
| --- | --- |
| Terminal | Rust grid, Unicode composition, alternate screen, resize, ANSI colors, bracketed paste, shell markers, focus and mouse reporting, OSC 52, links, selection, history, inspection and output search. Local tests exercise Vim, Chinese input, command replacement, replay and gaps in the output stream. |
| Workspace | Help with a resumable feature tour, multiple windows, top or left tabs, splits, zoom, pane rearrangement, multi-input, shortcut palette and persistent settings including tab cache, tile gaps, last-window restore, Dock icon, paste and cursor preferences. Tests restore layouts, evict and reopen a live shell, and process CLI block creation. |
| SSH and Host | Connection prompts, durable sessions, process list and signals, CPU, memory, GPU and network metrics, listening ports, saved services and forwarding. A disposable OpenSSH server verifies a live tunnel and recovery of the same shell and its offline output across disconnect and server restart. |
| Files | Local and SSH directories, transfers, cancellation and retry, conflict checks, staged saves, large-text paging with whole-file search and Quick Look. Tests include interrupted transfer, Unicode filenames and an 8 MiB remote edit. |
| Documents | TextKit editing with find, replace and line navigation. Optional Monaco loads local language workers. CSV uses indexed UTF-8 cell storage with on-demand native rows and background sorting. Markdown supports headings, searchable contents, Mermaid and relative images over local and SSH file connections. |
| Browser and app blocks | WKWebView browser with navigation, search and CLI selectors. VDOM uses an isolated WebKit view and process-scoped RPC for independent, inline and toolbar contexts. Tests cover render, stylesheet, event, replacement and cleanup with a simulated application process. |
| Completion and Command AI | JavaScriptCore lazily loads the shared providers, language heuristics and command risk classifier. Compose, fix, explain, review, CLI handoff and inline suggestions use the existing Go engine settings. Tests cover static completion, filenames, history, redaction and a local model fixture. |

### Limits and unverified cases

- Native is distributed only for Apple silicon. The ZIP is ad-hoc signed. Neither Apple notarization nor unattended installation is available.
- Per-host overrides are available in connections.json. Block preferences override host and global terminal settings. Completion respects a global or host opt-out. Some shortcuts, widgets, settings and the Quick Start still differ from the stable desktop UI. zsh reports its edited buffer. For shells without buffer reporting the client stops offering completions after an unrecognized editing sequence.
- UTF-8 editing is limited to 10 MiB. Larger text uses 64 KiB read-only pages with cancelable, case-sensitive literal search across page boundaries. Switching editor modes keeps text and selection and resets undo. Mixed line endings use TextKit. Rich Markdown is limited to 512 KiB. SSH images are limited to 8 MiB each and 32 MiB per preview. Unsupported references show alternative text. Remote metadata checks cannot atomically exclude concurrent path replacement. CSV tables wider than 512 columns fall back to text.
- WebKit loads on demand for browser and VDOM blocks, advanced code editing and Mermaid rendering. VDOM applications require a live owner process for interaction. System media previews depend on Quick Look support.
- Integration tests use disposable keys, a temporary encryption key, loopback SSH and a local AI endpoint. Production Keychain permissions, provider sign-in, remote GPU hardware, other operating systems and poor network conditions need separate validation.

## Reproduce the comparison

Use the same Mac, a logged-in desktop and release builds of both apps. The driver uses Accessibility access to place both windows on the main display and verifies the window bounds. The frame test additionally needs macOS 14 or later, screen recording and event-posting access for the runner. Install the repository's Node dependencies for the Electron driver.

```sh
task native:build
xcrun swiftc -O -parse-as-library native/tests/pixels.swift -o native/target/pixels
node native/tests/benchmark.mjs \
  --native 'native/target/GenieTerm Native.app' \
  --electron /Applications/GenieTerm.app \
  --tabs 1,10 --runs 3 \
  --out artifacts/native-workspace/verified.json
```

Pass `--keep-position` to leave window placement alone. That mode records the requested size and actual shell grid, skips checking the display position and needs no Accessibility permission. Add `--pixels native/target/pixels` to the default mode for frame capture. Keep the display awake and the benchmark window in the foreground.

Each run launches a fresh app and an isolated zsh configuration. Only the active tab runs the foreground workload. Every other tab has its own idle shell. The driver closes its Electron debugging connection before sampling.

- **Idle memory** sums macOS physical footprint across the app and its descendants, including helpers and shells, after a 15-second idle interval and a check of the final window position. This allows the shipping app's ten-second timer to release hidden WebGL contexts.
- **Output latency** measures writing 200,000 numbered CRLF lines through the PTY until a cursor-position query receives a reply. Each run contains five batches. This measures the terminal's processing of preceding bytes.
- **Output CPU** sums user and system CPU time for processes present in the app tree both before and after the five batches. This excludes the transient Python producer, external probe and WindowServer. The final snapshot follows a 300 ms settling period.
- **Key to visible frame** starts when a synthetic digit is posted to the target app and ends at the WindowServer timestamp of the frame that first shows the foreground application's response. The probe checks 25 color changes per run. This includes terminal input, shell PTY I/O and application painting. Physical keyboard and monitor latencies are outside this measurement.

Output processing includes persistent server storage in both apps. This measures the combined effect of the native shell and engine. Terminal-only memory excludes on-demand code editing, browsing, VDOM, and model-provider workloads.

## Preview build 4 against 1.7.4

The installed builds ran on the same M3 Pro Mac with macOS 26.5, 14-point terminal text and fresh profiles. The results below are medians of three valid launches per app and tab count. The driver requested 1050 × 708 points and used `--keep-position`. Active grids were 114 × 32 in Preview and 129 × 39 in 1.7.4. One single-tab Preview launch exited normally before sampling and was repeated. All 60 measured output batches received replies.

| Tabs | Build | Idle MiB | Processing time per 200,000 lines (ms) | CPU time per million lines (s) |
| ---: | --- | ---: | ---: | ---: |
| 1 | 1.7.4 | 370.1 | 66.2 | 0.704 |
| 1 | 1.8 Preview | 71.3 | 26.3 | 0.237 |
| 10 | 1.7.4 | 522.1 | 75.6 | 0.784 |
| 10 | 1.8 Preview | 80.7 | 28.0 | 0.244 |

This comparison covers the entire switch from Electron and xterm.js to the AppKit workspace and the Rust terminal. It cannot attribute savings to one component or predict memory usage with web panes open. The timing ends at the cursor reply. It excludes time to present the last frame and does not measure typing latency.
