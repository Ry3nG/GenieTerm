# Roadmap

GenieTerm 2 is a native macOS terminal for people who work across local and remote machines. It combines a fast Rust + CoreText terminal, durable SSH sessions, remote files, GPU host monitoring, and reviewed Command AI in a single lightweight workspace.

## Principles

- **macOS-native craft first.** Every frame, shortcut, selection gesture, and split pane should feel indistinguishable from the best native macOS developer tools. Measure memory and terminal responsiveness with the [native benchmark](docs/architecture/native-terminal.md#benchmark-methodology).
- **Remote-first workflow.** Clients are macOS-only, while remote `genie` helpers continue to support Linux (x64, arm64, mips, mips64), macOS, and Windows servers.
- **AI proposes, you decide.** Command AI writes, fixes, and explains commands using engines you already have, with zero cloud account or telemetry.
- **Compatible underneath.** Persisted workspaces, settings, and remote helper protocols remain compatible across upgrades.

## Shipped in 2.0

- Native AppKit + SwiftUI + Rust (`alacritty_terminal`) client promoted to `GenieTerm.app` with `.dmg` and SHA-256 verified `.zip` releases.
- Direct CoreText (`CTFontDrawGlyphs`) terminal renderer with pre-cached ASCII glyphs, pixel-crisp CoreGraphics box drawing / block elements / Braille, and colored single/double/curly/dotted/dashed underlines.
- Kitty Keyboard Protocol (`CSI u`), OSC 0/2 window titles, wide CJK/emoji cursors, `⌘`-hover link/path previews, `⌥`-drag rectangular block selection, `⌥`-click prompt cursor jump, `⌘K` clear scrollback, `⌘←`/`⌘→`/`⌘⌫` line editing, trackpad pinch-to-zoom, auto-scroll drag selection, and overlay scrollbar.
- Full Electron removal: lean Rust + Swift + Go repository and single-platform macOS CI/release pipeline.

## Next

- Optional Metal GPU-accelerated glyph atlas renderer for sustained 120Hz ProMotion multi-pane throughput.
- Deeper multi-host SSH session recovery benchmarks under saturated links and packet loss.
- Shell integration & inline prompt polish for zsh, bash, and fish (including richer command timing and exit diagnostics).
- Homebrew Cask distribution alongside GitHub Releases.

## Known limitations

- Builds are ad-hoc signed without Apple notarization, so macOS asks for first-launch approval and updates are replaced manually after SHA-256 verification.
- The Host view reports NVIDIA GPUs on remote Linux hosts.
- Durable sessions retain a bounded output buffer while disconnected and do not survive a remote host reboot.
- Command AI's Codex and Claude Code engines run locally on your Mac.
