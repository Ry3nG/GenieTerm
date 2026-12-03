<div align="center">
  <img src="./assets/genieterm-logo.png" alt="" width="80">
  <h1>GenieTerm</h1>
  <p>Native macOS terminal for local and remote machines — Rust speed, AppKit craft, durable SSH, remote files, GPU host monitoring, and Command AI.</p>
  <p>
    <a href="https://ry3ng.github.io/GenieTerm/#download"><strong>Download for macOS</strong></a> ·
    <a href="#install">Install</a> ·
    <a href="https://github.com/Ry3nG/GenieTerm/releases/latest">Release notes</a>
  </p>
  <p>macOS 13+ (Apple silicon) &nbsp; / &nbsp; Connects to Linux, macOS &amp; Windows hosts &nbsp; / &nbsp; Apache-2.0</p>
</div>

## Performance

On an Apple M3 Pro with a 14 pt font, the GenieTerm 2.0.0 process tree used a median **55 MiB** at idle with one local shell and **83 MiB** with ten. Writing 200,000 numbered lines to the foreground PTY and reading the terminal’s cursor-position reply took a median **41 ms** with one tab. This benchmark measures PTY output and parser throughput. [Workload, run ranges and reproduction steps](./docs/architecture/native-terminal.md#benchmark-methodology)

## Built for macOS & Remote Work

- **Direct CoreText + Rust terminal**: Pre-cached ASCII glyph batching, pixel-crisp CoreGraphics box drawing / block elements / Braille charts, colored undercurls (Neovim / LSP), Kitty keyboard encoding (`CSI u`), wide CJK/emoji cursors, and 10,000-line default scrollback.
- **Native macOS feel**: `⌘`-hover URL and file path previews, `⌥`-drag rectangular block selection, `⌥`-click prompt cursor jump, `⌘K` clear terminal, `⌘←`/`⌘→`/`⌘⌫` line editing, trackpad pinch-to-zoom, smart word and wrapped-line selection, double-click split equalize, and auto-fading overlay scrollbars.
- **Durable SSH sessions**: Reconnect to remote shells and coding agents (Claude Code, Codex) after laptop sleep or network drops via the bundled `genie` helper (Linux, macOS, and Windows remote hosts).
- **Remote Files & Host Monitor**: Browse, edit (TextKit or on-demand Monaco), and transfer remote folders over your existing SSH connection; monitor NVIDIA GPUs, CPU, memory, processes, and forward remote ports in one click.
- **Command AI**: Write, fix, and explain commands below the prompt using OpenAI-compatible, Anthropic, Ollama, Codex, or Claude Code engines — local-first, no account, no telemetry.

## Install

Download **[GenieTerm for macOS (Apple silicon · DMG)](https://ry3ng.github.io/GenieTerm/#download)** and drag **GenieTerm** to Applications. A verified `.zip` archive is also provided for manual installs and in-app update checks.

- **Signing**: GenieTerm is ad-hoc signed and does not carry Apple notarization. On first launch, macOS may ask you to allow it in **System Settings → Privacy & Security** ([Apple’s guide](https://support.apple.com/en-us/102445)).
- **Updating from 1.8.1**: Download and install the 2.0 DMG manually. The 1.8.1 updater recognizes the earlier package names. Existing 1.8 Native profiles carry over automatically. Desktop users can choose **Import a Copy** on first launch.
- **Updating from 2.0**: Choose **GenieTerm → Check for Updates…** to download and SHA-256 verify the latest release ZIP, then quit GenieTerm and replace `GenieTerm.app` in Applications.
- **Windows / Linux / Intel Mac**: Starting with 2.0, GenieTerm focuses exclusively on native Apple silicon macOS. The final cross-platform Electron release remains available in the [v1.8.1 archive](https://github.com/Ry3nG/GenieTerm/releases/tag/v1.8.1).

## Build from source

Requires macOS 13+, Xcode Command Line Tools, stable Rust, Go, Node.js, and [Task](https://taskfile.dev).

```sh
npm ci --ignore-scripts
task run       # build and open native/target/GenieTerm.app
task test      # run Rust, Swift, and loopback SSH workspace tests
task package   # build, test, package (.dmg + .zip), and verify
```

## Project

[Product direction](./docs/product-direction.md) · [Architecture](./docs/architecture/native-terminal.md) · [Roadmap](./ROADMAP.md) · [Release notes](./docs/releases/) · [Releasing](./docs/releasing.md) · [Contributing](./CONTRIBUTING.md) · [Security](./SECURITY.md)

GenieTerm began as a fork of [Wave Terminal](https://github.com/wavetermdev/waveterm). Licensed under [Apache-2.0](./LICENSE); see [NOTICE](./NOTICE) and [ACKNOWLEDGEMENTS.md](./ACKNOWLEDGEMENTS.md).
