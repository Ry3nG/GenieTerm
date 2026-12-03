// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

func testTerminalSettings() throws {
    let config: ToolData = [
        "settings": ["term:fontsize": 13.0, "term:forwardoffer": true, "term:durable": false, "term:commandcomposer": true],
        "connections": ["build": ["term:fontsize": 18.0, "term:forwardoffer": false, "term:durable": true,
                                  "term:commandcomposer": true, "cmd:env": ["EXAMPLE": "ignored"]]]
    ]
    let prefs = TerminalPreferences(config)
    let local = prefs.resolve([:])
    let remote = prefs.resolve(["connection": "build", "term:fontsize": NSNull()])
    let block = prefs.resolve(["connection": "build", "term:fontsize": 20.0, "term:commandcomposer": false])
    let disabled = TerminalPreferences(["connections": config["connections"]!]).resolve(["connection": "build"])
    guard local["term:fontsize"] as? Double == 13, disabled["term:commandcomposer"] as? Bool == false,
          local["term:durable"] as? Bool == false, remote["term:durable"] as? Bool == true,
          remote["term:forwardoffer"] as? Bool == false, remote["term:commandcomposer"] as? Bool == true,
          remote["term:fontsize"] as? Double == 18, remote["cmd:env"] == nil,
          block["term:fontsize"] as? Double == 20, block["term:commandcomposer"] as? Bool == false else {
        throw WaveError("Terminal override order or omitted false settings are incorrect.")
    }
    let valid = try SettingsEdits.values(["window:maxtabcachesize": "1", "window:tilegapsize": "0"])
    guard valid["window:maxtabcachesize"] as? Int == 1, valid["window:tilegapsize"] as? Int == 0,
          (try? SettingsEdits.values(["window:maxtabcachesize": "0"])) == nil,
          (try? SettingsEdits.values(["window:tilegapsize": "33"])) == nil else {
        throw WaveError("Invalid workspace setting range.")
    }
}

@MainActor
private func testWorkspaceChrome() throws {
    let pane = BlockPane(id: "host", object: ["meta": ["view": "host", "file": ""]], body: NSView())
    guard pane.title == "Host" else { throw WaveError("An empty file path hid the Host title.") }
    let window = WorkspaceWindow(id: "chrome", workspaceID: "1", state: [:])
    defer { window.close() }
    let host = window.host
    let draft = window.settingsDraft()
    draft.category = "Files"
    window.workspaceID = "other"
    guard window.settingsDraft().category == "Terminal" else { throw WaveError("Settings navigation crossed workspaces.") }
    window.workspaceID = "1"
    guard window.settingsDraft() === draft, draft.category == "Files" else { throw WaveError("Lost settings navigation.") }
    window.setFrame(NSRect(x: 0, y: 0, width: 1512, height: 949), display: false)
    let ids = (1...16).map { "Tab \($0)" }
    host.updateWorkspaces([("1", "Workspace")], activeID: "1")
    let two = Array(ids.prefix(2))
    host.updateTabs(ids: two, titles: two, selected: ids[0])
    host.layoutSubtreeIfNeeded()
    guard let strip = host.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView,
          let list = strip.documentView, list.subviews.count == 2, strip.frame.width < 400 else {
        throw WaveError("Workspace tabs stretched across the window.")
    }
    // Full-size title bars can automatically inset an NSScrollView, moving
    // its tabs under the panes even though the strip's frame looks correct.
    for button in list.subviews {
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        guard host.superview?.hitTest(point) === button else { throw WaveError("Title bar tab is unreachable.") }
    }
    // Primary navigation must not create a sheet, panel or secondary key window.
    let panels = ToolPanels.shared
    let tools = host.subviews.first(where: { $0.toolTip == "Tools" }) as? NSButton
    tools?.performClick(nil)
    guard let surface = panels.surface(in: window), surface.current?.title == "Tools",
          surface.superview === host, window.attachedSheet == nil,
          WorkspaceChoice.matching(WorkspaceChoice.tools, query: "terminal SSH").map(\.command) == ["ssh"] else {
        throw WaveError("Missing inline searchable tools.")
    }
    host.showWorkspaces()
    guard surface.depth == 2, surface.current?.title == "Workspaces" else {
        throw WaveError("Workspace picker did not share navigation.")
    }
    surface.goBack()
    host.hidesBar = true
    host.layoutSubtreeIfNeeded()
    guard surface.current?.title == "Tools", !surface.isHidden, panels.dismiss(in: window) else {
        throw WaveError("Back or hiding tabs broke inline tools.")
    }
    host.hidesBar = false
    let files: ToolData = ["meta": ["view": "preview", "file": "~"]]
    host.configureWidgets([
        "defwidget@files": ["blockdef": files, "label": "files", "display:order": -1],
        "script": ["blockdef": ["meta": ["controller": "cmd", "cmd": "pwd", "view": "term"]]],
        "hidden": ["blockdef": files, "display:hidden": true],
        "other": ["blockdef": files, "workspaces": ["2"]]
    ], workspaceID: "1")
    let focused = host.widgets.first?.resolved(connection: "server", cwd: "/src")["meta"] as? ToolData
    guard host.widgets.map(\.id) == ["defwidget@files", "script"], !host.widgetsVisible,
          host.widgets[0].isStandardAction, !host.widgets[0].needsReview, host.widgets[1].needsReview,
          focused?["file"] as? String == "/src", focused?["connection"] as? String == "server" else {
        throw WaveError("Widget filtering, command review or directory selection failed.")
    }
    let full = host.paneFrame
    host.widgetsVisible = true
    guard host.paneFrame.width < full.width else { throw WaveError("Widget rail covered the active pane.") }
    host.configure(["app:hidesidebar": true])
    guard host.paneFrame == full, host.widgetsVisible else { throw WaveError("Hiding sidebars lost the widget preference.") }
    host.widgetsVisible = false
    window.setFrame(NSRect(x: 0, y: 0, width: 380, height: 320), display: false)
    host.updateTabs(ids: ids, titles: ids, selected: ids[15])
    for position in ["top", "left"] {
        host.configure(["app:tabbar": position])
        host.layoutSubtreeIfNeeded()
        guard host.toolFrame.width >= host.bounds.width - 12,
              let overflow = host.subviews.first(where: { $0.toolTip == "All Tabs" }),
              !overflow.isHidden, host.bounds.contains(overflow.frame),
              let tab = list.subviews.last, strip.documentVisibleRect.contains(tab.frame),
              let close = tab.subviews.first as? NSButton, !close.isHidden, tab.bounds.contains(close.frame) else {
            throw WaveError("Active tab or its close button is clipped in \(position) tab bar.")
        }
        var target = ""
        host.action = { action, id in if action == "close-tab" { target = id } }
        close.performClick(nil)
        guard target == ids[15] else { throw WaveError("Wrong close-tab target.") }
    }
}

@MainActor
func testWorkspace(client: WaveClient) async throws {
    try testTerminalSettings()
    try testWorkspaceChrome()
    guard ProcessInfo.processInfo.environment["GENIETERM_NATIVE_HOME"] != nil else {
        throw WaveError("Workspace smoke requires an isolated native profile.")
    }
    var manager = WorkspaceManager(client: client)
    func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw WaveError(message) }
    }
    func wait(_ message: String, _ test: () -> Bool) async throws {
        for _ in 0..<600 {
            if test() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw WaveError("Timed out: " + message)
    }
    func mutate(_ task: @escaping @MainActor () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            manager.enqueue {
                do { try await task(); reply.resume() } catch { reply.resume(throwing: error) }
            }
        }
    }

    do {
        try await manager.start()
        guard let window = manager.current, let first = window.active, let pane = first.focusedPane,
              let firstTerminal = pane.terminal else { throw WaveError("Initial terminal missing.") }
        let workspaceID = window.workspaceID
        try await mutate {
            let previous = window.host.widgetsVisible
            try await manager.perform("toggle-widgets", in: window)
            let record = try await manager.object("workspace:" + workspaceID)
            try check((record["meta"] as? ToolData)?["layout:widgetsvisible"] as? Bool == !previous &&
                      window.host.widgetsVisible == !previous, "Widget preference did not reach server and workspace.")
            try await manager.perform("toggle-widgets", in: window)
        }
        try await wait("initial interactive shell") { firstTerminal.screen?.bracketedpaste == true }
        try await testToolNavigation(manager, window: window, terminal: firstTerminal)
        try await testSettingsDraft(manager, window: window)
        firstTerminal.send("echo 中文")
        try await wait("zsh prompt integration") { firstTerminal.promptInput?.text == "echo 中文" }
        let replacement = "nativeProbe=retained; sleep 0.4; printf '%s%s\\n' backstage- 中文"
        try check(firstTerminal.insertCommand(replacement, run: true), "Could not replace the live zsh command.")
        try await mutate {
            try await manager.perform("rename-tab", in: window)
            try check(ToolPanels.shared.surface(in: window)?.current?.title == "Rename Tab", "Tab renaming opened outside the workspace.")
            manager.dispatch("close-block", in: window)
            try check(!ToolPanels.shared.isPresented(in: window) && window.active === first, "Close should dismiss tools first.")
            window.host.showTabs()
            try await manager.newTab(in: window)
            try check(!ToolPanels.shared.isPresented(in: window), "Tab switch left an old navigation target open.")
        }
        guard let second = window.active, let term = second.focusedPane?.terminal else { throw WaveError("New tab missing.") }
        try check(second.id != first.id && firstTerminal.window == nil && term.window === window, "Tab switch left two tabs attached.")
        try await mutate {
            try await manager.renameTab("Workspace smoke", in: window)
            try await manager.moveTab(in: window, by: -1)
            try await manager.perform("split-down", in: window)
        }
        try check(window.tabIDs.first == second.id && manager.tabName(second) == "Workspace smoke", "Tab rename or ordering was lost.")
        try check(second.panes.count == 2 && second.layout.root?.sideBySide == false, "Split down did not tile two panes.")
        window.host.configure(["app:tabbar": "left", "window:tilegapsize": 7])
        window.host.layoutSubtreeIfNeeded()
        try check(window.host.paneFrame.minX > 0 && (second.view as? PaneSplit)?.dividerThickness == 7,
                  "Sidebar and pane gap settings did not reach the active split.")
        window.host.configure(WorkspaceManager.settings)
        window.host.layoutSubtreeIfNeeded()
        try await wait("both split panes attached") {
            second.panes.values.allSatisfy { $0.window === window && $0.body.frame.height > 20 }
        }
        let order = second.layout.leaves.compactMap(\.blockID)
        try await mutate {
            try await manager.movePane(order[1], to: order[0], position: "center", in: second)
            try check(second.layout.leaves.first?.blockID == order[1], "Pane swap failed.")
            try await manager.movePane(order[1], to: order[0], position: "down", in: second)
        }
        try check(second.layout.leaves.compactMap(\.blockID) == order, "Dragging to a split edge lost pane order.")
        try await wait("split shell prompts") { second.panes.values.allSatisfy { $0.terminal?.screen?.bracketedpaste == true } }
        try await mutate { try await manager.perform("multi-input", in: window) }
        term.insertText("printf '%s%s\\n' input- broadcast\r", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("multi-input") {
            second.panes.values.allSatisfy { pane in
                pane.terminal?.screen?.lines.contains { $0.map(\.text).joined().contains("input-broadcast") } == true
            }
        }
        try await mutate { try await manager.perform("zoom", in: window) }
        try check(!second.multiInput && second.panes.values.filter { $0.window === window }.count == 1,
                  "Zoom left a hidden pane attached or receiving input.")
        try await mutate {
            try await manager.perform("zoom", in: window)
            try await manager.perform("font-up", in: window)
            try await manager.activate(first.id, in: window)
        }
        try await wait("background terminal output") {
            firstTerminal.canSuspend && firstTerminal.screen?.lines.contains { $0.map(\.text).joined().contains("backstage-中文") } == true
        }
        try await mutate {
            try await manager.activate(second.id, in: window)
            manager.trimCache(limit: 1)
            try check(manager.tabs[first.id] == nil, "Idle tab renderer was not evicted.")
            try await manager.activate(first.id, in: window)
        }
        guard let replay = window.active?.focusedPane?.terminal else { throw WaveError("Missing restored terminal") }
        try await wait("cache replay") { replay.screen?.atprompt == true }
        replay.send("echo session-$nativeProbe\r")
        try await wait("session preserved after cache eviction") {
            replay.screen?.lines.contains { $0.map(\.text).joined().contains("session-retained") } == true
        }
        try await mutate {
            try await manager.activate(second.id, in: window)
            try await manager.newWorkspace("Workspace test", in: window)
            try await manager.newWindow(workspaceID: workspaceID)
        }
        let temporaryWorkspace = window.workspaceID
        try check(manager.windows.count == 2 && temporaryWorkspace != workspaceID, "Workspace creation or second window failed.")
        let originalSize = second.focusedPane?.terminal?.fontSize
        await manager.stop()
        manager = WorkspaceManager(client: client)
        try await manager.start()
        guard let restored = manager.window(for: workspaceID), let tab = restored.active else {
            throw WaveError("Original workspace was not restored.")
        }
        try check(manager.windows.count == 2 && tab.id == second.id && tab.panes.count == 2 &&
                  tab.layout.root?.sideBySide == false && tab.focusedPane?.terminal?.fontSize == originalSize,
                  "Window, tab, font or split layout did not survive restoration.")
        try await mutate {
            try await manager.perform("close-block", in: restored)
            try check(tab.panes.count == 1, "Closing pane failed.")
            try await manager.closeTab(in: restored)
        }
        try check(restored.active?.id == first.id && !restored.tabIDs.contains(tab.id), "Closing tab failed.")
        let cliData: [String: Any] = ["tabid": first.id, "focused": true, "targetblockid": pane.id, "targetaction": "splitright",
                                      "blockdef": ["meta": ["controller": "shell", "view": "term"]]]
        guard let external = try await client.rpc("createblock", cliData) as? String else {
            throw WaveError("CLI block creation failed.")
        }
        try await wait("external layout WPS event") {
            restored.active?.focusedPane?.id == String(external.dropFirst(6)) && restored.active?.panes.count == 2
        }
        try await wait("external shell prompt") { restored.active?.focusedPane?.terminal?.screen?.atprompt == true }
        try await mutate { try await manager.perform("close-block", in: restored) }
        try await testBackendEditorRemoval(manager, in: restored)
        try await mutate { try await testConnectionSwitch(manager, window: restored) }
        try await testVDOMContexts(manager, window: restored)
        if let extra = manager.window(for: temporaryWorkspace) {
            try await mutate {
                _ = try await client.service("window", "CloseWindow", [extra.id, true])
                manager.remove(extra)
                try await manager.switchWorkspace(temporaryWorkspace, in: restored)
                try await manager.deleteWorkspace(in: restored)
            }
        }
        try check(!manager.workspaces.contains(where: { $0.0 == temporaryWorkspace }), "Workspace deletion failed.")
        await manager.stop()
        print("Native workspace passed tab order, Unicode background output, splits, zoom, multi-window restore and deletion.")
    } catch {
        await manager.stop()
        throw error
    }
}

@MainActor
func testBackendEditorRemoval(_ manager: WorkspaceManager, in originalWindow: WorkspaceWindow) async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("original".utf8).write(to: file)
    for scope in ["block", "tab", "window"] {
        let window: WorkspaceWindow = try await withCheckedThrowingContinuation { reply in
            manager.enqueue {
                do {
                    var window = originalWindow
                    if scope == "tab" { try await manager.newTab(in: window) }
                    if scope == "window" {
                        try await manager.newWindow()
                        guard let created = manager.current, created !== originalWindow else { throw WaveError("Missing test window.") }
                        window = created
                    }
                    try await manager.addBlock(FileLocation(file.path).block(edit: true), in: window)
                    reply.resume(returning: window)
                } catch { reply.resume(throwing: error) }
            }
        }
        guard let tab = window.active, let block = tab.focusedPane, let tool = block.body as? NativeFilesView else {
            throw WaveError("Missing editor for external " + scope + " close.")
        }
        await tool.reading?.value
        guard let editor = tool.editor else { throw WaveError("Editor did not open.") }
        let draft = "Unsaved " + scope
        editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        var prompted = false
        let keepEditing = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil {
                    prompted = true
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                }
            }
        }
        RunLoop.main.add(keepEditing, forMode: .modalPanel)
        defer { keepEditing.invalidate() }
        switch scope {
        case "block": _ = try await manager.client.rpc("deleteblock", ["blockid": block.id])
        case "tab": _ = try await manager.client.service("workspace", "CloseTab", [window.workspaceID, tab.id, false])
        default: _ = try await manager.client.service("window", "CloseWindow", [window.id, false])
        }
        for _ in 0..<350 {
            if tool.blockID == nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await withCheckedContinuation { ready in manager.enqueue { ready.resume() } }
        guard prompted, let retained = tool.window, retained !== window, tool.blockID == nil,
              !tool.disposed, tool.dirty, tool.editor?.string == draft else {
            throw WaveError("External " + scope + " close lost the live document or skipped its review.")
        }
        prompted = false
        let review = CloseReview()
        let canQuit = await manager.canClose(review)
        review.finish()
        guard !canQuit, prompted else { throw WaveError("Quit skipped the retained editor after external " + scope + " close.") }
        guard await tool.save(), try String(contentsOf: file, encoding: .utf8) == draft else {
            throw WaveError("Could not save the retained editor after external " + scope + " close.")
        }
        retained.performClose(nil)
        for _ in 0..<350 {
            if tool.disposed { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard tool.disposed, !retained.isVisible else { throw WaveError("The retained editor could not close.") }
    }
}
