// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

extension WorkspaceManager {
    func dispatch(_ command: String, value: String = "", in target: WorkspaceWindow? = nil) {
        if command == "new-window", (target ?? current) == nil {
            enqueue { try await self.newWindow(workspaceID: value) }
            return
        }
        guard let window = target ?? current else { return }
        if command == "close-block", value.isEmpty, ToolPanels.shared.dismiss(in: window) { return }
        if command == "focus-pane", let tab = window.active {
            focus(value, tab: tab, window: window, moveResponder: false)
            return
        }
        enqueue { try await self.perform(command, value: value, in: window) }
    }

    func perform(_ command: String, value: String = "", in window: WorkspaceWindow) async throws {
        guard windows[window.id] === window, let tab = window.active, let pane = tab.focusedPane else { return }
        switch command {
        case "new-window": try await newWindow()
        case "widget": try await openWidget(value, in: window)
        case "toggle-widgets":
            _ = try await client.service("object", "UpdateObjectMeta",
                ["workspace:" + window.workspaceID, ["layout:widgetsvisible": !window.host.widgetsVisible]])
        case "workspaces": window.host.showWorkspaces()
        case "tabs": window.host.showTabs()
        case "workspace": try await switchWorkspace(value, in: window)
        case "new-workspace", "rename-workspace", "delete-workspace", "workspace-earlier", "workspace-later":
            try await workspaceAction(command, value: value, in: window)
        case "new-tab": try await newTab(in: window)
        case "tab":
            ToolPanels.shared.dismiss(in: window)
            try await activate(value, in: window)
        case "previous-tab", "next-tab", "tab-number":
            guard let current = window.tabIDs.firstIndex(of: tab.id) else { return }
            let count = window.tabIDs.count
            let offset = command == "previous-tab" ? -1 : 1
            let index = command == "tab-number" ? (Int(value) ?? 0) - 1 : (current + offset + count) % count
            if window.tabIDs.indices.contains(index) { try await activate(window.tabIDs[index], in: window) }
        case "rename-tab":
            let targetID = value.isEmpty ? tab.id : value
            let initialName = tabs[targetID].map(tabName) ?? tabTitle(targetID)
            editName("Rename Tab", name: initialName, in: window) { name in
                try await self.renameTab(name, id: targetID, in: window)
            }
        case "tab-earlier", "tab-later":
            try await moveTab(in: window, by: command == "tab-earlier" ? -1 : 1)
        case "close-tab":
            try await closeTab(id: value.isEmpty ? nil : value, in: window)
        case "close-block":
            guard value.isEmpty || value == pane.id else { return }
            if let app = pane.inlineApp {
                try await closeApp(.inline, id: app.id, in: pane)
                return
            }
            if tab.panes.count == 1 { try await closeTab(in: window); return }
            let review = CloseReview()
            defer { review.finish() }
            guard confirmClosing([pane], title: "Close this block?", key: "window:confirmclose"),
                  await pane.lifecycle?.canClose(review) != false else { return }
            _ = try await client.service("object", "DeleteBlock", [pane.id])
            try await activate(tab.id, in: window, persist: false, approvedRemoval: pane.id)
        case "zoom":
            guard tab.panes.count > 1 else { return }
            tab.layout.zoomedID = tab.layout.zoomedID == nil ? tab.layout.focusedID : nil
            tab.rebuild()
            window.host.show(tab)
            try await saveLayout(tab)
        case "focus":
            ToolPanels.shared.dismiss(in: window)
            pane.focus()
        case "pane-number":
            if let index = Int(value), tab.layout.leaves.indices.contains(index), let id = tab.layout.leaves[index].blockID {
                focus(id, tab: tab, window: window, moveResponder: true)
            }
        case "multi-input": tab.setMultiInput(!tab.multiInput)
        case "toggle-bar":
            _ = try await client.rpc("setconfig", ["app:hidetabbar": !window.host.hidesBar])
        case "focus-left", "focus-right", "focus-up", "focus-down":
            focusNeighbor(command, tab: tab, window: window)
        case "terminal", "split-right", "split-down":
            var meta: [String: Any] = ["view": "term", "controller": "shell"]
            meta["connection"] = pane.meta["connection"]
            meta["cmd:cwd"] = pane.terminal?.cwd ?? pane.meta["cmd:cwd"]
            try await addBlock(meta, in: window, below: command == "split-down")
        case "files", "editor", "browser", "host":
            let views = ["files": "preview", "editor": "codeeditor", "browser": "web", "host": "host"]
            var meta: [String: Any] = ["view": views[command]!]
            if command != "browser" { meta["connection"] = pane.meta["connection"] }
            if command == "files" { meta["file"] = pane.terminal?.cwd ?? pane.meta["cmd:cwd"] ?? "~" }
            try await addBlock(meta, in: window)
        case "font-up", "font-down", "font-reset":
            guard let terminal = pane.terminal else { return }
            let size = min(72, max(6, terminal.fontSize + (command == "font-up" ? 1 : -1)))
            let meta: [String: Any] = command == "font-reset" ? ["term:fontsize": NSNull()] : ["term:fontsize": size]
            _ = try await client.service("object", "UpdateObjectMeta", ["block:" + pane.id, meta])
            terminal.setFontSize(command == "font-reset" ? inheritedFontSize(pane.meta) : size)
        case "reconnect": try await pane.terminal?.reconnect()
        case "previous-command": pane.terminal?.previousCommand(nil)
        case "next-command": pane.terminal?.nextCommand(nil)
        case "live-output": pane.terminal?.jump(to: 0)
        case "clear-terminal": pane.terminal?.clearTerminal()
        case "search" where pane.terminal == nil:
            let item = NSMenuItem()
            item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
            NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
        case "whatsnew":
            guard let notes = NativeReleaseNotes.bundled() else { throw Self.failure("Release notes are unavailable.") }
            notes.show(in: window)
        case "tour":
            let terminal = tab.layout.leaves.compactMap(\.blockID).compactMap { tab.panes[$0] }.first { $0.terminal != nil }
            let source = pane.terminal != nil ? pane : terminal ?? pane
            let state = try await client.service("client", "GetClientData", []) as? ToolData ?? [:]
            let ctx = ToolContext(client: client, terminal: source.terminal, block: source.object,
                                  open: opener(tabID: tab.id, blockID: source.id))
            ToolPanels.shared.show("Feature Tour", size: NSSize(width: 450, height: 250), in: window.host) {
                FeatureTour(ctx: ctx, state: state, close: $0)
            }
        case "change-connection": try await changeConnection(value, pane: pane, tab: tab, window: window)
        case "ssh", "ai", "explain", "fix", "history", "search", "settings", "help", "palette", "completion", "inspector", "sessions":
            showTool(command, client: client, terminal: pane.terminal, block: pane.object,
                     open: opener(tabID: tab.id, blockID: pane.id))
        default: throw Self.failure("Unknown workspace action: " + command)
        }
    }

    private func editName(_ title: String, name: String, button: String = "Rename", in window: WorkspaceWindow,
                          save: @escaping (String) async throws -> Void) {
        let workspaceID = window.workspaceID
        ToolPanels.shared.show(title, size: NSSize(width: 420, height: 180), fitContent: true, in: window.host) { close in
            WorkspaceNameField(name: name, button: button, cancel: close) { newName in
                close()
                self.enqueue {
                    guard self.windows[window.id] === window, window.workspaceID == workspaceID else { return }
                    try await save(newName)
                }
            }
        }
    }

    private func workspaceAction(_ command: String, value: String, in window: WorkspaceWindow) async throws {
        let id = window.workspaceID
        let name = workspaces.first(where: { $0.0 == id })?.1 ?? "Workspace"
        window.host.updateWorkspaces(workspaces, activeID: id)
        switch command {
        case "workspace-earlier", "workspace-later":
            moveWorkspace(window, by: command == "workspace-earlier" ? -1 : 1)
        case "new-workspace":
            editName("New Workspace", name: value, button: "Create", in: window) { name in
                try await self.newWorkspace(name, in: window)
            }
        case "rename-workspace":
            editName("Rename Workspace", name: name, in: window) { new in
                _ = try await self.client.service("workspace", "UpdateWorkspace", [id, new, "", "", true])
                try await self.refreshWorkspaces()
            }
        case "delete-workspace":
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Delete “" + name + "” and all its tabs?"
            alert.informativeText = "This closes all terminals in this workspace and removes its saved layout."
            let deleteButton = alert.addButton(withTitle: "Delete Workspace")
            if #available(macOS 11, *) { deleteButton.hasDestructiveAction = true }
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try await deleteWorkspace(in: window)
        default: break
        }
    }

    func newWorkspace(_ name: String, in window: WorkspaceWindow) async throws {
        guard let id = try await client.service("workspace", "CreateWorkspace", [name, "", "", true]) as? String else {
            throw Self.failure("Could not create workspace")
        }
        try await switchWorkspace(id, in: window)
    }

    func deleteWorkspace(in window: WorkspaceWindow) async throws {
        let id = window.workspaceID
        let review = CloseReview()
        defer { review.finish() }
        guard await canClose(review, workspace: id) else { return }
        if let replacement = workspaces.first(where: { self.window(for: $0.0) == nil }) {
            try await switchWorkspace(replacement.0, in: window)
        } else {
            try await newWorkspace("Workspace", in: window)
        }
        _ = try await client.service("workspace", "DeleteWorkspace", [id])
        for tab in Array(tabs.values) where tab.workspaceID == id { discard(tab) }
        try await refreshWorkspaces()
    }

    func renameTab(_ name: String, id targetID: String? = nil, in window: WorkspaceWindow) async throws {
        guard let id = targetID ?? window.active?.id else { return }
        var record = try await object("tab:" + id)
        record["name"] = name
        _ = try await client.service("object", "UpdateObject", [record, true])
        if window.active?.id == id {
            try await activate(id, in: window, persist: false)
        } else {
            rememberTabName(id, name: name)
            updateTitles(window)
        }
    }

    func moveTab(in window: WorkspaceWindow, by step: Int) async throws {
        guard let tab = window.active, let i = window.tabIDs.firstIndex(of: tab.id), window.tabIDs.indices.contains(i + step) else { return }
        try await moveTab(tab.id, to: window.tabIDs[i + step], in: window)
    }

    func moveTab(_ source: String, to target: String, in window: WorkspaceWindow) async throws {
        let state = try await object("workspace:" + window.workspaceID)
        guard var ids = state["tabids"] as? [String],
              let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: target) else { return }
        ids.remove(at: from)
        ids.insert(source, at: to)
        _ = try await client.rpc("updateworkspacetabids", ["args": [window.workspaceID, ids] as [Any]])
        window.tabIDs = ids
        updateTitles(window)
    }

    func movePane(_ source: String, to target: String, position: String, in tab: WorkspaceTab) async throws {
        guard let window = window(for: tab.workspaceID), window.active === tab else { return }
        tab.layout.move(source, to: target, position: position)
        tab.rebuild()
        window.host.show(tab)
        updateTitles(window)
        try await saveLayout(tab)
    }

    func closeTab(id targetID: String? = nil, in window: WorkspaceWindow) async throws {
        guard let id = targetID ?? window.active?.id, window.tabIDs.contains(id) else { return }
        let isActive = window.active?.id == id
        let always = Self.settings["tab:confirmclose"] as? Bool == true
        let review = CloseReview()
        defer { review.finish() }
        if let loaded = tabs[id] {
            guard confirmClosing(Array(loaded.panes.values), title: "Close this tab?",
                                 key: always ? "tab:confirmclose" : "window:confirmclose", always: always),
                  await loaded.canClose(review) else { return }
        } else if always {
            guard confirmClosing([], title: "Close this tab?", key: "tab:confirmclose", always: true) else { return }
        }
        let response = try await client.service("workspace", "CloseTab", [window.workspaceID, id, true]) as? [String: Any]
        if let loaded = tabs[id] { discard(loaded) }
        window.tabIDs.removeAll { $0 == id }
        if !isActive {
            updateTitles(window)
            return
        }
        if let next = response?["newactivetabid"] as? String, !next.isEmpty {
            try await activate(next, in: window, persist: false)
        } else {
            remove(window)
            try await refreshWorkspaces()
            if !hasOpenWindows {
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        }
    }

    func addBlock(_ meta: [String: Any], in window: WorkspaceWindow, below: Bool = false, job: String? = nil) async throws {
        try await addBlock(definition: ["meta": meta], in: window, below: below, job: job)
    }

    func addBlock(definition: ToolData, in window: WorkspaceWindow, below: Bool = false, job: String? = nil, magnified: Bool = false) async throws {
        guard let tab = window.active, let pane = tab.focusedPane else { return }
        ToolPanels.shared.dismiss(in: window)
        let data: [String: Any] = ["tabid": tab.id, "blockdef": definition, "focused": true, "magnified": magnified,
                                  "targetblockid": pane.id, "targetaction": below ? "splitdown" : "splitright"]
        let ref = try await client.rpc("createblock", data) as? String
        if let job {
            guard let ref, ref.hasPrefix("block:") else { throw Self.failure("Missing new terminal ID") }
            let id = String(ref.dropFirst(6))
            do { _ = try await client.rpc("jobcontrollerattachjob", ["blockid": id, "jobid": job]) }
            catch {
                _ = try? await client.service("object", "DeleteBlock", [id])
                throw error
            }
        }
        try await activate(tab.id, in: window, persist: false)
    }

    func opener(tabID: String, blockID: String) -> ([String: Any]) -> Void {
        { [weak self] meta in
            guard let self else { return }
            self.enqueue {
                if let id = meta["blockid"] as? String {
                    let pane = try await self.focusBlock(id)
                    if meta["startts"] != nil {
                        let found = try await self.findCommand(meta, pane: pane, focus: true)
                        if !found { throw Self.failure("The original output is no longer retained in this terminal.") }
                    }
                    return
                }
                guard let tab = self.tabs[tabID], tab.panes[blockID] != nil else {
                    throw Self.failure("The original tab has closed.")
                }
                _ = try await self.focusBlock(blockID)
                guard let window = self.window(for: tab.workspaceID) else { return }
                if let action = meta["action"] as? String {
                    if action == "attach-job", let job = meta["jobid"] as? String {
                        try await self.addBlock(["view": "term", "controller": "shell", "term:durable": true,
                            "connection": meta["connection"] ?? ""], in: window, job: job)
                    } else if action == "change-connection", let pane = tab.panes[blockID] {
                        try await self.changeConnection(meta["value"] as? String ?? "", durable: meta["durable"] as? Bool,
                                                        pane: pane, tab: tab, window: window)
                    } else { try await self.perform(action, value: meta["value"] as? String ?? "", in: window) }
                } else { try await self.addBlock(meta, in: window) }
            }
        }
    }

    func focusBlock(_ id: String) async throws -> BlockPane {
        let known = tabs.values.first { $0.panes[id] != nil }
        var workspaceID = known?.workspaceID
        var tabID = known?.id
        if known == nil {
            let block = try await object("block:" + id)
            guard let ref = block["parentoref"] as? String, ref.hasPrefix("tab:") else {
                throw Self.failure("The original block has no tab.")
            }
            let tid = String(ref.dropFirst(4))
            for (wid, _) in workspaces {
                let state = try await object("workspace:" + wid)
                if (state["tabids"] as? [String])?.contains(tid) == true { tabID = tid; workspaceID = wid; break }
            }
        }
        guard let wid = workspaceID, let tid = tabID else { throw Self.failure("Original workspace not found.") }
        if window(for: wid) == nil { try await newWindow(workspaceID: wid) }
        guard let window = window(for: wid) else { throw Self.failure("Original window not found.") }
        if window.active?.id != tid { try await activate(tid, in: window) }
        guard let tab = window.active, let pane = tab.panes[id] else { throw Self.failure("Original block not found.") }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        focus(id, tab: tab, window: window, moveResponder: true)
        return pane
    }

    private func focus(_ id: String, tab: WorkspaceTab, window: WorkspaceWindow, moveResponder: Bool) {
        guard let pane = tab.panes[id], let leaf = tab.layout.leaves.first(where: { $0.blockID == id }) else { return }
        if tab.layout.focusedID != leaf.id {
            tab.layout.focusedID = leaf.id
            if tab.layout.zoomedID != nil {
                tab.layout.zoomedID = nil
                tab.rebuild()
                window.host.show(tab)
            }
            for item in tab.panes.values { item.focused = item === pane }
            updateTitles(window)
            enqueue { try await self.saveLayout(tab) }
        }
        if moveResponder {
            ToolPanels.shared.dismiss(in: window)
            pane.focus()
        }
    }

    private func focusNeighbor(_ direction: String, tab: WorkspaceTab, window: WorkspaceWindow) {
        guard let pane = tab.focusedPane else { return }
        let source = pane.convert(pane.bounds, to: nil)
        let horizontal = direction == "focus-left" || direction == "focus-right"
        let sign: CGFloat = direction == "focus-left" || direction == "focus-down" ? -1 : 1
        let candidates = tab.panes.values.compactMap { target -> (String, CGFloat)? in
            guard target !== pane, target.window === window else { return nil }
            let rect = target.convert(target.bounds, to: nil)
            let dx = rect.midX - source.midX, dy = rect.midY - source.midY
            guard sign * (horizontal ? dx : dy) > 0 else { return nil }
            return (target.id, abs(dx) + abs(dy))
        }
        if let best = candidates.min(by: { $0.1 < $1.1 }) { focus(best.0, tab: tab, window: window, moveResponder: true) }
    }

    private func findCommand(_ data: [String: Any], pane: BlockPane, focus: Bool) async throws -> Bool {
        guard let term = pane.terminal, let time = (data["startts"] as? NSNumber)?.int64Value,
              let command = data["command"] as? String else { return false }
        if let id = (data["commandblockid"] as? NSNumber)?.int64Value, id != time { return false }
        let stream = data["streamid"] as? String
        // A recently restored terminal may still be replaying its output from Go.
        for _ in 0..<(focus ? 30 : 1) {
            if term.screen?.altscreen == true { return false }
            if let mark = term.retainedCommands().first(where: {
                ($0.started == time || (stream?.isEmpty == false && $0.streamid == stream)) && $0.text == command
            }) {
                if focus { term.jump(to: mark) }
                return true
            }
            if !focus || term.screen?.atprompt == true { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func request(_ command: String, data: Any, route: String) async throws -> Any {
        let values = data as? [String: Any] ?? [:]
        switch command {
        case "focuswindow":
            if let id = data as? String, let window = windows[id] {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        case "setblockfocus": if let id = data as? String { _ = try await focusBlock(id) }
        case "webselector":
            guard let id = values["blockid"] as? String, let tid = values["tabid"] as? String,
                  let tab = tabs[tid], tab.workspaceID == values["workspaceid"] as? String,
                  let web = tab.panes[id]?.body as? NativeWebView else {
                throw Self.failure("The browser block is not open.")
            }
            return try await web.selector(values)
        case "vdomcreatecontext", "vdomasyncinitiation":
            let id = String(route.dropFirst("feblock:".count))
            guard !stopping, route.hasPrefix("feblock:"), let source = values["_nativeSource"] as? String,
                  source.hasPrefix("proc:"), UUID(uuidString: String(source.dropFirst(5))) != nil else {
                throw Self.failure("Invalid VDOM route or block.")
            }
            if command == "vdomasyncinitiation" {
                let pane = tabs.values.lazy.compactMap({ $0.panes[id] }).first
                guard let view = (pane?.body as? NativeVDomView) ?? embedded(id)?.view, view.route == source else {
                    throw Self.failure("Mismatched VDOM source.")
                }
                view.requestUpdate()
                return NSNull()
            }
            let target = values["target"] as? ToolData ?? [:]
            let meta: ToolData = ["view": "vdom", "vdom:route": source, "vdom:persist": values["persist"] as? Bool ?? false]
            return try await withCheckedThrowingContinuation { reply in
                enqueue {
                    do { reply.resume(returning: try await self.createApp(id: id, target: target, meta: meta)) }
                    catch { reply.resume(throwing: error) }
                }
            }
        case "termcommandblock", "termgetscrollbacklines":
            let id = String(route.dropFirst("feblock:".count))
            guard let pane = tabs.values.lazy.compactMap({ $0.panes[id] }).first, let term = pane.terminal else {
                throw Self.failure("Unknown terminal " + route)
            }
            if command == "termcommandblock" {
                let focus = values["focus"] as? Bool ?? false
                if focus { _ = try await focusBlock(id) }
                return ["retained": try await findCommand(values, pane: pane, focus: focus)]
            }
            guard let screen = term.currentGrid() else { throw Self.failure("Terminal is still loading.") }
            let total = screen.rows + screen.history
            let start = max(0, min(total, values["linestart"] as? Int ?? 0))
            let end = values["lineend"] as? Int ?? 0
            var first = screen.rows - (end > 0 ? min(total, end) : total)
            var last = screen.rows - start - 1
            if values["lastcommand"] as? Bool == true {
                guard let command = term.retainedCommands().last else { throw Self.failure("No retained shell command.") }
                first = command.row
                last = screen.cursor.row - screen.offset - (command.running ? 0 : 1)
            }
            let output = term.capturedText(from: first, to: last, grid: screen)
            let lines = output.isEmpty ? [] : output.components(separatedBy: "\n")
            return ["totallines": total, "linestart": max(0, screen.rows - last - 1),
                    "lines": lines, "lastupdated": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]
        case "electronsystembell": NSSound.beep()
        case "getupdatechannel": return "stable"
        case "notify":
            if let current {
                workspaceNotice(values["title"] as? String ?? "GenieTerm", values["body"] as? String ?? "", in: current)
            }
        default: throw Self.failure("Unsupported UI command: " + command)
        }
        return NSNull()
    }
}
