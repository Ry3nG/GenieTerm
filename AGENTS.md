@/Users/zrgong/Code/GenieTerm/.kilocode/rules/rules.md

---

## Project Architecture (GenieTerm 2.0)

GenieTerm 2 is a native macOS application (Swift AppKit/SwiftUI + Rust `alacritty_terminal` + Go `wavesrv`/`genie` helpers):

- `native/macos/` — Swift AppKit/SwiftUI workspace, direct CoreText renderer (`terminaldraw.swift`), input/Kitty keyboard (`terminalkeys.swift`), SSH/Host/Files/Command AI/Settings/Updater.
- `native/src/` — Rust terminal engine (`alacritty_terminal`), command marker tracker, scrollback search, CSV indexer (`libgenieterm_native.a`).
- `native/web/` — Minimal JS modules bundled for JavaScriptCore completions and on-demand VDOM views.
- `pkg/`, `cmd/` — Go workspace server (`wavesrv`) and cross-platform remote SSH helpers (`genie`).
- `site/` — Static GenieTerm 2.0 product page deployed to GitHub Pages.

## Common Commands

- `task build` — Build `native/target/GenieTerm.app`.
- `task test` — Run Rust unit tests and Swift window/workspace/SSH tests.
- `task package` — Test, package `.dmg` and `.zip`, and run packaged verification.
- `task check` — Run Go tests, native tests, and formatting checks.
- `npm run site:verify` — Verify `site/` with Playwright across viewports.
