// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

// Edit a real field and dismiss the page without applying anything. Neither
// the isolated server's config nor another workspace should see the edit.
@MainActor
func testSettingsDraft(_ manager: WorkspaceManager, window: WorkspaceWindow) async throws {
    let edits = window.settingsDraft()
    let panels = ToolPanels.shared
    let marker = "Test Mono"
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
    defer { panels.dismiss(in: window); edits.discard() }
    try await manager.perform("settings", in: window)
    let family = try await findField { $0.placeholderString == "System monospace" }
    guard window.makeFirstResponder(family), let editor = family.currentEditor() as? NSTextView else {
        throw WaveError("Could not edit a setting from the tool page.")
    }
    editor.selectAll(nil)
    editor.insertText(marker, replacementRange: editor.selectedRange())
    panels.dismiss(in: window)
    try await manager.perform("settings", in: window)
    _ = try await findField { $0.stringValue == marker }
    guard edits.values["term:fontfamily"] as? String == marker,
          WorkspaceManager.settings["term:fontfamily"] as? String != marker else {
        throw WaveError("An unapplied setting was discarded or saved automatically.")
    }
    print("Settings retained a live text edit across dismissal without applying it.")
}
