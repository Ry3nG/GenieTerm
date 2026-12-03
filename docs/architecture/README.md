<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Architecture

The macOS app owns windows, tabs, panes and terminal input. AppKit draws the visible Rust terminal grid with CoreText and CoreGraphics. The Go workspace server persists objects and files, routes RPCs, and manages remote connections and jobs. [Native terminal, build and keyboard shortcuts](native-terminal.md)

- [Blocks and layout](blocks-and-layout.md) covers workspace state and terminal ownership.
- [Connections](connections.md) covers SSH, helper installation and reconnection.
- [Configuration](config.md) describes profile paths and configuration updates.
- [Shell integration](shell-integration.md) describes the markers used for command history.
- [Command AI](command-ai.md) describes the engine, context preview and local review.
- [Performance](performance.md) covers the native benchmark and durable output transport.

The client opens authenticated HTTP and WebSocket connections to its bundled `wavesrv` process through `native/macos/waveclient.swift`. Server entry points live in `cmd/server/` and `cmd/wsh/`. The `Wave*` object names and `wshrpc` routes are part of the persistent data and helper protocols.
