<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Native macOS workspace

GenieTerm Native is a separately installed macOS build. An AppKit window hosts native panes and menus. Rust runs the Alacritty terminal, tracks shell commands, searches scrollback and indexes CSV tables. The Go workspace server and remote helpers share the GenieTerm 1.7.3 protocol and manage sessions, files, connection profiles and AI requests.

## Build and open

Use a Mac with Xcode command-line tools, stable Rust, Node.js, Go and Task.

```sh
npm ci --ignore-scripts
task native:run
task native:test
```

The local build produces `native/target/GenieTerm Native.app`, ad-hoc signed for the build machine. It uses the CPU architecture of the build host and targets macOS 12 or newer. Task builds the server and helpers from this checkout. Set `GENIETERM_NATIVE_SERVER` and `GENIETERM_NATIVE_HELPER` to override the local binaries. The bundle includes helper payloads for macOS, Linux and Windows hosts. CI uses the local helper for its loopback SSH fixture.

| Action | Shortcut |
| --- | --- |
| New shell tab / window | ⌘T / ⌘⇧N |
| Close block / tab | ⌘W / ⌘⇧W |
| Previous / next tab | ⌘⇧[ / ⌘⇧] |
| Split right / below | ⌘D / ⌘⇧D |
| Zoom / broadcast input within the tab | ⌘M / ⌃⇧I |
| Command palette / SSH connections | ⌘⇧P / ⌘G |
| Complete a command / Command AI | ⌃Space / ⌘⇧Space |
| Find in scrollback / inspect output | ⌘F / click a command marker |
| Previous / next command | ⌘⇧↑ / ⌘⇧↓ |
| Open a file path or web link | ⌘-click in the terminal |

## Profile and session lifecycle

The default profile lives in `~/Library/Application Support/GenieTerm Native`. First launch offers an import if a desktop workspace database is present. Quit the desktop app first. The import holds the source lock, checks both database schema versions and prepares a new profile in a temporary directory. It copies windows, workspaces, tabs, layouts, blocks, retained terminal files, command history, settings, themes and connection definitions. It publishes the result with a directory move. Profiles with differing database versions and an existing native destination are rejected.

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
| Documents | TextKit editing with find, replace and line navigation. Optional Monaco loads local language workers. CSV uses indexed UTF-8 cell storage with on-demand native rows and background sorting. Markdown supports headings, a contents menu, Mermaid and relative images over local and SSH file connections. |
| Browser and app blocks | WKWebView browser with navigation, search and CLI selectors. VDOM uses an isolated WebKit view and process-scoped RPC for independent, inline and toolbar contexts. Tests cover render, stylesheet, event, replacement and cleanup with a simulated application process. |
| Completion and Command AI | JavaScriptCore lazily loads the shared providers, language heuristics and command risk classifier. Compose, fix, explain, review, CLI handoff and inline suggestions use the existing Go engine settings. Tests cover static completion, filenames, history, redaction and a local model fixture. |

### Limits and unverified cases

- Release signing, notarization, public downloads and automatic updates for this bundle need a separate distribution channel. Only the arm64 desktop build has been exercised. The shipped desktop app also has platform-specific integrations and release onboarding.
- Per-host overrides are available in connections.json. Block preferences override host and global terminal settings. Completion respects a global or host opt-out. The command gutter and inspector, native menu and Quick Start use different interactions from the desktop UI. zsh reports its edited buffer. For shells without buffer reporting the client stops offering completions after an unrecognized editing sequence.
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

Add `--pixels native/target/pixels` for frame capture. Keep the display awake and the benchmark window in the foreground.

Each run launches a fresh app and an isolated zsh configuration. Only the active tab runs the foreground workload. Every other tab has its own idle shell. The driver closes its Electron debugging connection before sampling.

- **Idle memory** sums macOS physical footprint across the app and its descendants, including helpers and shells, after a 15-second idle interval and a check of the final window position. This allows the shipping app's ten-second timer to release hidden WebGL contexts.
- **Output latency** measures writing 200,000 numbered CRLF lines through the PTY until a cursor-position query receives a reply. Each run contains five batches. This measures the terminal's processing of preceding bytes.
- **Output CPU** sums user and system CPU time for processes present in the app tree both before and after the five batches. This excludes the transient Python producer, external probe and WindowServer. The final snapshot follows a 300 ms settling period.
- **Key to visible frame** starts when a synthetic digit is posted to the target app and ends at the WindowServer timestamp of the frame that first shows the foreground application's response. The probe checks 25 color changes per run. This includes terminal input, shell PTY I/O and application painting. Physical keyboard and monitor latencies are outside this measurement.

Output processing includes persistent server storage in both apps. This measures the combined effect of the native shell and engine. Terminal-only memory excludes on-demand code editing, browsing, VDOM, and model-provider workloads.


## Measurements on Apple silicon

On December 2, 2026, an 11-core M3 Pro with 18 GiB of RAM and macOS 26.5 ran GenieTerm Native 0.2.0 and the installed GenieTerm 1.7.3. The window occupied approximately 1050 × 708 points on the same built-in 2× display. Both used 14-point text. Their active terminal grids measured 119 × 34 and 123 × 39 cells respectively. Each table entry is a median across three fresh launches. Each output time is first reduced to the median of the five batches within a launch. All 60 cursor queries returned.

| Tabs | App | Idle MiB | ms per 200,000 lines | CPU seconds per 1,000,000 lines |
| ---: | --- | ---: | ---: | ---: |
| 1 | GenieTerm 1.7.3 | 581.2 | 104.3 | 1.011 |
| 1 | Native | 69.9 | 29.5 | 0.302 |
| 10 | GenieTerm 1.7.3 | 715.9 | 93.2 | 1.131 |
| 10 | Native | 97.5 | 22.3 | 0.262 |

The native build used 88% and 86% less idle memory with one and ten tabs, respectively. It processed the batches 3.5× and 4.2× as fast and used 70% and 77% less CPU time. The one-tab native footprint ranged from 69.1 to 192.6 MiB. This pass used the original 1.7.3 server. Subsequent builds fixed races in one-way delivery, durable job cleanup and pane resize. Further runs have also shown slower outliers, including a native one-tab run with a median of 419 ms per batch. VDOM was inactive throughout.

Desktop focus and window placement affect these numbers. In a separate 12-launch pass before the final window-position check and settings additions, the one-tab medians were 67.6 MiB and 21.8 ms for Native, 417.1 MiB and 75.8 ms for 1.7.3. With ten tabs they were 95.2 MiB and 23.1 ms for Native, 433.1 MiB and 85.6 ms for 1.7.3. The Electron helper process accounted for much of the variation between passes. Both builds used the Go server throughout. These results apply to terminal throughput and resource consumption for this workload.

Only four of twelve optional keyboard-to-frame probes completed. macOS moved or minimized test windows during capture in both apps. The available samples cannot establish a change in typing latency.
