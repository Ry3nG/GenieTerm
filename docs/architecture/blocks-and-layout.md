<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Blocks and layout

The workspace contains tabs. Each tab stores a tiling layout whose leaves refer to block IDs. The native window builds and updates the split tree in `native/macos/workspace.swift` and `layouttree.swift`. The server stores workspace, tab, layout and block objects in `pkg/wstore/`.

A terminal block has a server-side controller and a native terminal view. `native/macos/waveterminal.swift` attaches to its output, reads saved history and observes file, connection and controller events. The Rust engine in `native/src/engine/` maintains the grid and command markers. `native/macos/terminaldraw.swift` draws the visible grid.

Use `task test` to exercise tab selection, split persistence and workspace restoration. [Native shortcuts and interaction](native-terminal.md#keyboard-shortcuts)
