<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Configuration

The macOS app stores configuration under `~/Library/Application Support/GenieTerm Native/config/`. Settings → Configuration opens individual JSON files or the config folder. An explicit profile or `GENIETERM_NATIVE_HOME` selects a different profile root. `WaveClient` passes its `config` directory to the bundled `wavesrv` as `WAVETERM_CONFIG_HOME`.

## Files and precedence

`settings.json` contains global overrides. A user can set just one preference, for example `{"term:ligatures": false}`. Other files configure connections, terminal themes, backgrounds and widgets. `pkg/wconfig/settingsconfig.go` defines their Go representations.

`ReadFullConfig()` starts with embedded files in `pkg/wconfig/defaultconfig/` and merges user files over them. For each config part and each source, it reads `<part>/*.json` in descending filename order, then `<part>.json`. Later entries take precedence when they define the same setting. The loader reports malformed JSON in the full config's error list.

In Swift, `TerminalPreferences.resolve` in `native/macos/workspace.swift` combines global terminal settings with supported host overrides from `connections.json`, then applies terminal block metadata. A global or host opt-out for `term:commandcomposer` takes precedence over a block opt-in. App-wide controls such as the tab bar use global settings directly.

## Saving and live updates

`native/macos/settings.swift` sends `setconfig` when a control changes or a text field commits. The Go server checks field names and types and writes the patch to `settings.json`. Sending a JSON null removes the top-level override so lower-priority settings apply again. Use `setconnectionsconfig` for host settings and `setmeta` for block metadata.

The native workspace initially calls `getfullconfig`. The Go file watcher publishes a `config` event containing `data.fullconfig` after a reload. The workspace updates its cached settings and reapplies them to live views. Settings preserves newer pending edits and uncommitted text when a snapshot arrives.

## Schema and tests

`task build:schema` regenerates the checked-in files under `schema/` from Go declarations. The app packages them in `Contents/Resources/schema/` for the server's `/schema/` route. All global keys are optional in a user settings file. The merged response must still carry an explicit false or zero whenever its absence would change a client's behavior.

Run `go test ./cmd/generateschema ./pkg/wconfig` for schema and persistence coverage. `task test` exercises the native Settings controls and workspace updates.
