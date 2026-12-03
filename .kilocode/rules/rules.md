GenieTerm 2 is a native macOS terminal built with Swift (AppKit/SwiftUI), Rust (`alacritty_terminal`), and a Go backend (`wavesrv` + cross-platform remote `genie` helpers). Internals keep their Wave names for database and remote-helper compatibility.

### Coding Guidelines

- **Go Conventions**:
  - Don't use custom enum types in Go; use string constants.
  - Prefer `Printf()` over `Println()`.
  - Use `Make` rather than `New` for struct initialization funcs.
  - Place `const` declarations at the top of files.
  - Prefer `lock.Lock(); defer lock.Unlock()` inside helper functions.
  - All JSON field names must be lowercase without underscores.
- **Swift & Rust Conventions**:
  - Keep `native/macos/` lean, idiomatic AppKit/SwiftUI with zero unnecessary abstractions.
  - Keep `native/src/` small, safe, and covered by unit tests in `native/src/engine/tests.rs`.
  - Keep profiles, databases, settings, and remote helper/job-manager protocols backward-compatible across versions.
- **General**:
  - Prefer early returns over deep nesting.
  - Use `2026` for copyright years in new or updated files.
  - Only add comments that explain *why*, non-obvious edge cases, or invariants — never narrate what code does.
  - Avoid over-engineering and defensive bloat.
  - Keep responses concise and direct.
