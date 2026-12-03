// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

@MainActor
func testPendingSettings() throws {
    let draft = SettingsDraft()
    let old: ToolData = ["term:lineheight": 1.0, "term:fontfamily": "Menlo", "term:fontsize": 12]
    let first = draft.beginSave(["term:lineheight": 1.05])
    let next = draft.beginSave(["term:lineheight": 1.1, "term:fontfamily": NSNull()])
    draft.finishSave(first)
    let displayed = draft.displaying(old)
    guard displayed["term:lineheight"] as? Double == 1.1, displayed["term:fontfamily"] == nil,
          displayed["term:fontsize"] as? Int == 12 else {
        throw WaveError("An earlier settings reply overwrote newer pending edits.")
    }
    draft.finishSave(next)
    guard draft.displaying(old)["term:fontfamily"] as? String == "Menlo",
          SettingsEdits.format("term:lineheight", 1.05) == "1.05",
          SettingsEdits.format("term:lineheight", 1.125) == "1.125",
          SettingsEdits.format("term:lineheight", 1.0) == "1.0" else {
        throw WaveError("Settings reload or line-height precision regression.")
    }
}

// Verify Settings applies changes immediately on commit (macOS native instant-apply)
// and propagates them to live WorkspaceManager.settings, including clearing back to default.
@MainActor
func testSettingsDraft(_ manager: WorkspaceManager, window: WorkspaceWindow) async throws {
    try testPendingSettings()
    let panels = ToolPanels.shared
    let marker = "Menlo"
    func fields(_ view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable, field.isEnabled { return [field] }
        return view.subviews.flatMap(fields)
    }
    func findField(where match: (NSTextField) -> Bool) async throws -> NSTextField {
        for _ in 0..<150 {
            if let page = panels.surface(in: window)?.current, page.title == "Settings",
               let field = fields(page.bodyView).first(where: match) { return field }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw WaveError("Could not reach the font family settings field.")
    }
    defer {
        panels.dismiss(in: window)
        Task { _ = try? await manager.client.rpc("setconfig", ["term:fontfamily": NSNull()]) }
    }
    try await manager.perform("settings", in: window)
    let family = try await findField { $0.placeholderString == "System monospace" }
    guard window.makeFirstResponder(family), let editor = family.currentEditor() as? NSTextView else {
        throw WaveError("Could not edit a setting from the tool page.")
    }
    editor.selectAll(nil)
    editor.insertText(marker, replacementRange: editor.selectedRange())
    // Commit via Return key (instant-apply)
    if let ret = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                  isARepeat: false, keyCode: 36) {
        NSApp.sendEvent(ret)
    }
    for _ in 0..<100 {
        if WorkspaceManager.settings["term:fontfamily"] as? String == marker { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    guard WorkspaceManager.settings["term:fontfamily"] as? String == marker else {
        throw WaveError("Settings commit did not apply live to WorkspaceManager.settings.")
    }
    // Also verify window:maxtabcachesize saves cleanly (int conversion bug regression check)
    _ = try await manager.client.rpc("setconfig", ["window:maxtabcachesize": 12])
    let full = try await manager.client.rpc("getfullconfig", NSNull()) as? ToolData
    let updated = (full?["settings"] as? ToolData)?["window:maxtabcachesize"] as? Int
    guard updated == 12 else { throw WaveError("window:maxtabcachesize did not persist: \(String(describing: updated))") }
    _ = try await manager.client.rpc("setconfig", ["term:fontfamily": NSNull(), "window:maxtabcachesize": 10])
    panels.dismiss(in: window)
    print("Settings instant-apply and int config persistence verified.")
}
