# Contributing to GenieTerm

GenieTerm 2 is an Apple silicon macOS terminal for local and remote work. Command blocks, durable SSH sessions, remote files and host monitoring are good starting points. For a larger change, open an issue to discuss the design.

## Set up

Use an Apple silicon Mac with Xcode Command Line Tools, Node.js 22, the Go version specified in `go.mod`, stable Rust and [Task](https://taskfile.dev/installation/).

```sh
git clone https://github.com/Ry3nG/GenieTerm.git
cd GenieTerm
npm ci
task run
```

`task run` builds and opens `native/target/GenieTerm.app`. The macOS client lives in `native/macos/`, the Rust terminal engine in `native/src/`, and the Go workspace server and remote helper in `cmd/` and `pkg/`. The `Wave*` names identify persisted objects and helper protocols. [Architecture guide](docs/architecture/README.md) · [Code conventions](.kilocode/rules/rules.md)

## Check a change

- Run `task check` for Go tests, native Rust and Swift tests, loopback SSH and formatting.
- Run `task generate` after changing RPC declarations or configuration types and review the generated Go and schema changes.
- Run `task package` to build and verify the Apple silicon DMG and ZIP. Both appear under `native/target/`.
- For product page changes, install Chromium with `npx playwright install chromium` and run `npm run site:verify`. For app UI changes, check a narrow pane and include screenshots when they help a reviewer.

Keep pull requests focused, include regression coverage for behavior changes, and describe what you tested. Record user-visible changes in the upcoming release notes. [Release guide](docs/releasing.md)
