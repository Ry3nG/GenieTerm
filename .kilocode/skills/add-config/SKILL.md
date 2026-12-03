---
name: add-config
description: Add a GenieTerm configuration key, wire it to a native consumer and verify persistence and overrides.
---

<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Add a configuration setting

1. Define the lowercase, colon-separated key in `SettingsType` in `pkg/wconfig/settingsconfig.go`. Choose a pointer when unset and zero have different meanings. For a value field, check how `omitempty` affects the merged `getfullconfig` response. A native fallback of `true`, for example, requires an explicit `false` to survive serialization.
2. Add a built-in default to `pkg/wconfig/defaultconfig/settings.json` if every profile should receive one. Keep consumer fallbacks consistent with the default.
3. Implement the setting in its native or server consumer. For terminal display settings, inspect `TerminalPreferences.resolve` in `native/macos/workspace.swift` and `TerminalView.configure` in `native/macos/terminalview.swift`. For host overrides, add the same key and type to `ConnKeywords`. For supported block overrides, use the corresponding metadata key. Global settings work without host or block declarations.
4. For a control in Settings, update `native/macos/settings.swift`. Use the existing binding or row for its type and add any input validation in `SettingsEdits`. Clearing a user override sends `NSNull()` through `setconfig`.
5. Run `task build:schema` and include the regenerated schema. Run `go test ./cmd/generateschema ./pkg/wconfig` to check the shipped schema, optional keys and config serialization. Exercise the native behavior with `task test`. Cover explicit false or zero, clearing to the default and any host or block precedence the new setting supports.

See `docs/architecture/config.md` for profile paths, file precedence and live updates.
