<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# GenieTerm 2 Native macOS Architecture

GenieTerm 2 is a native macOS application for Apple silicon (macOS 13+) with the following components:

- **AppKit + SwiftUI (`native/macos/`)**: Window management, tiled split layouts, native tab bar, direct CoreText (`CTFontDrawGlyphs`) + CoreGraphics terminal rendering, pixel-crisp box drawing / block elements / Braille, colored undercurls, Host GPU monitor, remote file browser, TextKit editor, and in-window tools (Command AI, SSH, History, Settings).
- **Rust terminal engine (`native/src/`)**: `alacritty_terminal` VT/ANSI state machine, Kitty keyboard mode negotiation, OSC 0/2 titles, semantic command marker tracking, scrollback search, rectangular block extraction, and indexed CSV storage, compiled as `libgenieterm_native.a` and linked directly into `GenieTerm`.
- **Go workspace server & remote helpers (`cmd/`, `pkg/`)**: Persists workspaces, layouts, settings, and terminal scrollback over loopback HTTP/WebSocket, and bundles cross-platform `genie` remote helpers for Linux (`x64`, `arm64`, `mips`, `mips64`), macOS (`arm64`, `x64`), and Windows (`x64`, `arm64`) SSH hosts.
- **On-demand web assets (`native/web/`)**: Lightweight JavaScriptCore completion/risk classifier bundle (`commands.js`) and on-demand WKWebView bundles for Monaco, Mermaid, and VDOM blocks — loaded only when opened.

## Build & Test

```sh
npm ci --ignore-scripts
task run       # Build and open native/target/GenieTerm.app
task test      # Rust unit tests + Swift window, workspace, and loopback SSH tests
task package   # Test, build .dmg + .zip, and verify extracted bundle and launch
```

## Keyboard Shortcuts

| Action | Shortcut |
| --- | --- |
| New shell tab / window | ⌘T / ⌘⇧N |
| Close block / tab | ⌘W / ⌘⇧W |
| Previous / next tab | ⌘⇧[ / ⌘⇧] |
| Split right / below | ⌘D / ⌘⇧D |
| Zoom block / broadcast multi-input | ⌘M / ⌃⇧I |
| Clear terminal & scrollback | ⌘K |
| Command palette / SSH connections | ⌘⇧P / ⌘G |
| Complete command / Command AI | ⌃Space / ⌘⇧Space |
| Find in scrollback / previous & next command | ⌘F / ⌘⇧↑ / ⌘⇧↓ |
| Start / end of line / delete to start of line | ⌘← / ⌘→ / ⌘⌫ |
| Open link or file path | ⌘-hover & ⌘-click |
| Rectangular block selection / jump prompt cursor | ⌥-drag / ⌥-click |
| Zoom font size | ⌘+ / ⌘- / ⌘0 or trackpad pinch |
| Equalize split panes | Double-click split divider |

## Profile Continuity

- Profile data lives in `~/Library/Application Support/GenieTerm Native` (distinct from 1.x Desktop's lowercase `genieterm` directory on case-insensitive APFS), preserving existing 1.8 Native/Preview profiles and Keychain secrets automatically.
- If a 1.x Desktop profile exists and no native profile is present yet, first launch offers a safe one-time **Import a Copy** flow without modifying the original profile.
- For isolated development or tests, set `GENIETERM_NATIVE_HOME=/path/to/profile`.

## Benchmark Methodology

Run `native/tests/benchmark.mjs` against a packaged `GenieTerm.app`:

```sh
task build
node native/tests/benchmark.mjs --native native/target/GenieTerm.app --tabs 1,10 --runs 3 --keep-position --out artifacts/2.0/bench.json
```

Each run starts an isolated profile with the requested number of interactive zsh sessions and a 14 pt terminal font. After 15 seconds at idle, the harness sums the macOS physical footprint of the app process tree, including the workspace server and shells.

In the foreground PTY, the workload writes 200,000 numbered CRLF lines followed by a cursor-position query. Timing ends when the workload reads the terminal’s reply. This measures output delivery and parsing. It excludes the wait for the display to present a frame. Five timed bursts per run give one million lines in total. The CPU metric uses process CPU deltas across the five bursts.

For a separate key-to-captured-frame probe, compile `native/tests/pixels.swift` and pass the executable with `--pixels` in place of `--keep-position`. Frame capture requires a visible window and macOS capture permissions.

### GenieTerm 2.0.0 measurements

An Apple M3 Pro running macOS 26.5 ran build 200 with a 117 × 32 cell terminal and a 14 pt font. Each row is a separate launch. The last column gives the median of the five timed writes and cursor replies in that launch.

| Live local shells | Launch | Idle process tree (MiB) | 200,000 lines to reply (ms) |
| ---: | ---: | ---: | ---: |
| 1 | 1 | 87.1 | 40.8 |
| 1 | 2 | 55.3 | 40.5 |
| 1 | 3 | 55.2 | 40.3 |
| 10 | 1 | 83.6 | 42.4 |
| 10 | 2 | 83.0 | 36.1 |
| 10 | 3 | 83.3 | 38.9 |

The one-shell footprint ranged from 55.2 to 87.1 MiB across launches. The median of all 15 one-shell burst timings was 40.5 ms. System load, shell configuration and terminal dimensions can affect these measurements.
