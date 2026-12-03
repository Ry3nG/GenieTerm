<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Product direction

GenieTerm 2 focuses exclusively on being a native macOS terminal workspace for remote engineering. Opening the app leads straight to an interactive terminal, while keeping durable SSH, remote files, GPU host monitoring, and reviewed Command AI one shortcut away.

## Platform Focus

- **Client:** macOS 13+ on Apple silicon (`GenieTerm.app`, distributed as `.dmg` and verified `.zip`).
- **Remote hosts:** Cross-platform `genie` helpers for Linux (`x64`, `arm64`, `mips`, `mips64`), macOS (`arm64`, `x64`), and Windows (`x64`, `arm64`).
- **Legacy cross-platform builds:** Electron Desktop builds for Windows, Linux, and Intel Macs remain archived at `v1.8.1`. Existing 1.x Mac Desktop profiles can be imported once on first launch of GenieTerm 2; 1.8 Native profiles continue in place.

## Feature Priorities

| Capability | Direction | Reason |
| --- | --- | --- |
| Terminal rendering, input latency, IME, protocols, SSH recovery | Invest first | Directly defines the feel of every single session. |
| Remote files, transfers, Host GPU monitor, port forwarding | Keep contextual | Eliminates context switching during remote development. |
| Command history, output inspection, and Command AI | Keep compact and docked | Solves concrete terminal tasks without cluttering the viewport. |
| Cross-platform desktop clients (Electron / Win / Linux) | Retired in 2.0 | Eliminates ~80k lines of web/Electron code and multi-platform release drag so every engineering cycle goes into macOS excellence. |

Before adding any new surface or abstraction, ask whether it removes real friction from daily terminal work and whether it keeps the codebase lean. Avoid defensive bloat and speculative features.
