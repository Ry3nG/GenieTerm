// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@MainActor
func testWorkspace(client: WaveClient) async throws {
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
        try await wait("initial interactive shell") { firstTerminal.screen?.bracketedpaste == true }
        firstTerminal.send("echo 中文")
        try await wait("zsh prompt integration") { firstTerminal.promptInput?.text == "echo 中文" }
        let replacement = "nativeProbe=retained; sleep 0.4; printf '%s%s\\n' backstage- 中文"
        try check(firstTerminal.insertCommand(replacement, run: true), "Could not replace the live zsh command.")
        try await mutate { try await manager.newTab(in: window) }
        guard let second = window.active, let term = second.focusedPane?.terminal else { throw WaveError("New tab missing.") }
        try check(second.id != first.id && firstTerminal.window == nil && term.window === window, "Tab switch left two tabs attached.")
        try await mutate {
            try await manager.renameTab("Workspace smoke", in: window)
            try await manager.moveTab(in: window, by: -1)
            try await manager.perform("split-down", in: window)
        }
        try check(window.tabIDs.first == second.id && manager.tabName(second) == "Workspace smoke", "Tab rename or ordering was lost.")
        try check(second.panes.count == 2 && second.layout.root?.sideBySide == false, "Split down did not tile two panes.")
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
        try await mutate { try await manager.perform("close-block", in: restored) }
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
