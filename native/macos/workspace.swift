// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

struct TerminalPreferences {
    private let defaults: ToolData
    private let connections: [String: ToolData]

    init(_ config: ToolData) {
        let settings = config["settings"] as? ToolData ?? [:]
        var defaults = Self.options(settings)
        // Older full-config responses omit these flags when their effective value is false.
        defaults["term:commandcomposer"] = settings["term:commandcomposer"] as? Bool ?? false
        defaults["app:rightclickpaste"] = settings["app:rightclickpaste"] as? Bool ?? false
        defaults["commandai:inline"] = settings["commandai:inline"]
        self.defaults = defaults
        // Never pass SSH credentials or connection environment variables to a view.
        connections = (config["connections"] as? ToolData ?? [:]).compactMapValues {
            guard let map = $0 as? ToolData else { return nil }
            let options = Self.options(map)
            return options.isEmpty ? nil : options
        }
    }

    private static func options(_ data: ToolData) -> ToolData {
        data.filter { key, value in key.hasPrefix("term:") && !(value is NSNull) }
    }

    func resolve(_ meta: ToolData) -> ToolData {
        var values = defaults
        let remote = connections[meta["connection"] as? String ?? ""]
        if let remote { values.merge(remote) { _, new in new } }
        values.merge(Self.options(meta)) { _, new in new }
        // The desktop composer treats a global or host opt-out as a veto.
        if defaults["term:commandcomposer"] as? Bool == false || remote?["term:commandcomposer"] as? Bool == false {
            values["term:commandcomposer"] = false
        }
        return values
    }
}

@MainActor
final class WorkspaceManager: NSObject, NSWindowDelegate {
    static private(set) var settings: [String: Any] = [:]
    static private(set) var themes: [String: Any] = [:]
    private static var widgets: ToolData = [:]
    static private(set) var preferences = TerminalPreferences([:])

    private static func loadConfig(_ config: ToolData) {
        settings = config["settings"] as? ToolData ?? [:]
        themes = config["termthemes"] as? ToolData ?? [:]
        widgets = config["widgets"] as? ToolData ?? [:]
        preferences = TerminalPreferences(config)
    }
    let client: WaveClient
    private(set) var windows: [String: WorkspaceWindow] = [:]
    private(set) var tabs: [String: WorkspaceTab] = [:]
    private var retainedTools: [NSWindow: NativeToolView] = [:]
    var hasOpenWindows: Bool { !windows.isEmpty || !retainedTools.isEmpty }
    private var names: [String: String] = [:]
    private var recentTabs: [String] = []
    private var recentWindows: [String] = []
    private(set) var workspaces: [(String, String)] = []
    private var orderKey = ""
    private var observers = [UUID]()
    private var frameWrites: [String: Task<Void, Never>] = [:]
    private var tail: Task<Void, Never>?
    private var pendingRefresh = Set<String>()
    private(set) var stopping = false
    var current: WorkspaceWindow? {
        if let key = NSApp.keyWindow as? WorkspaceWindow, windows[key.id] === key { return key }
        if let main = NSApp.mainWindow as? WorkspaceWindow, windows[main.id] === main { return main }
        for id in recentWindows.reversed() {
            if let window = windows[id] { return window }
        }
        return windows.values.first
    }

    func tabTitle(_ id: String) -> String { names[id] ?? "Tab" }
    func rememberTabName(_ id: String, name: String) { names[id] = name }

    init(client: WaveClient) { self.client = client }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "GenieTermWorkspace", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // AppKit actions and notifications can interleave at every service call.
    // Serialize mutations so a queued close or split sees the previous result.
    func enqueue(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !stopping else { return }
        let previous = tail
        tail = Task {
            await previous?.value
            do { try await operation() }
            catch {
                fputs("GenieTerm: " + error.localizedDescription + "\n", stderr)
                if let current, !stopping { workspaceNotice("Workspace", error.localizedDescription, in: current) }
            }
        }
    }

    func object(_ ref: String) async throws -> [String: Any] {
        guard let object = try await client.service("object", "GetObject", [ref]) as? [String: Any] else {
            throw Self.failure("Missing object " + ref)
        }
        return object
    }

    private func objects(_ refs: [String]) async throws -> [[String: Any]] {
        guard !refs.isEmpty else { return [] }
        return try await client.service("object", "GetObjects", [refs]) as? [[String: Any]] ?? []
    }

    func start(tabCount: Int = 1) async throws {
        let config = try await client.rpc("getfullconfig", NSNull()) as? [String: Any]
        Self.loadConfig(config ?? [:])
        applyAppearance()
        client.handleRequest = { [weak self] command, data, route in
            guard let self else { throw WorkspaceManager.failure("Workspace is closed") }
            return try await self.request(command, data: data, route: route)
        }
        let state = try await client.service("client", "GetClientData", []) as? [String: Any]
        orderKey = "workspaceOrder." + (state?["oid"] as? String ?? "")
        for id in (state?["windowids"] as? [String] ?? []).reversed() {
            if let record = try await client.service("window", "GetWindow", [id]) as? [String: Any] {
                try await showWindow(record)
            }
        }
        if windows.isEmpty { try await newWindow() }
        if let current {
            while current.tabIDs.count < tabCount { try await newTab(in: current) }
        }
        try await refreshWorkspaces()
        observers = [
            client.observe("config") { [weak self] event in
                guard let config = (event["data"] as? [String: Any])?["fullconfig"] as? [String: Any] else { return }
                Self.loadConfig(config)
                self?.applySettings()
            },
            client.observe("waveobj:update") { [weak self] event in
                if let change = event["data"] as? [String: Any] { self?.updated(change) }
            },
            client.observe("workspace:update") { [weak self] _ in self?.refreshSoon("workspaces") },
            client.observe("native:serverevent") { [weak self] event in
                if let data = event["data"] as? [String: Any] { self?.serverEvent(data) }
            }
        ]
        try await client.subscribed()
    }

    func newWindow(workspaceID: String = "") async throws {
        if let window = window(for: workspaceID) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let record = try await client.service("window", "CreateWindow", [NSNull(), workspaceID])
        guard let state = record as? [String: Any] else { throw Self.failure("Window creation failed") }
        try await showWindow(state)
    }

    private func showWindow(_ state: [String: Any]) async throws {
        guard let id = state["oid"] as? String, let workspaceID = state["workspaceid"] as? String else {
            throw Self.failure("Missing window or workspace identifier")
        }
        let window = WorkspaceWindow(id: id, workspaceID: workspaceID, state: state)
        window.host.configure(Self.settings)
        windows[id] = window
        recentWindows.removeAll { $0 == id }
        recentWindows.append(id)
        window.host.action = { [weak self, weak window] name, value in
            guard let self, let window else { return }
            self.dispatch(name, value: value, in: window)
        }
        window.host.reorder = { [weak self, weak window] source, target in
            guard let self, let window else { return }
            self.enqueue { try await self.moveTab(source, to: target, in: window) }
        }
        try await present(window)
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        window.active?.focusedPane?.focus()
    }

    func window(for workspaceID: String) -> WorkspaceWindow? {
        windows.values.first { $0.workspaceID == workspaceID }
    }

    func refreshWorkspaces() async throws {
        let entries = try await client.service("workspace", "ListWorkspaces", []) as? [[String: Any]] ?? []
        let ids = entries.compactMap { $0["workspaceid"] as? String }
        let records = try await objects(ids.map { "workspace:" + $0 })
        let stored = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        let order = stored + ids.filter { !stored.contains($0) }
        workspaces = order.compactMap { id in
            guard let ws = records.first(where: { $0["oid"] as? String == id }) else { return nil }
            return (id, ws["name"] as? String ?? "Workspace")
        }
        updateWorkspaceNames()
    }

    private func updateWorkspaceNames() {
        for window in windows.values { window.host.updateWorkspaces(workspaces, activeID: window.workspaceID) }
    }

    func moveWorkspace(_ window: WorkspaceWindow, by step: Int) {
        guard let i = workspaces.firstIndex(where: { $0.0 == window.workspaceID }), workspaces.indices.contains(i + step) else { return }
        workspaces.swapAt(i, i + step)
        UserDefaults.standard.set(workspaces.map { $0.0 }, forKey: orderKey)
        updateWorkspaceNames()
    }

    func switchWorkspace(_ id: String, in window: WorkspaceWindow) async throws {
        ToolPanels.shared.dismiss(in: window)
        if let existing = self.window(for: id) {
            updateWorkspaceNames()
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        _ = try await client.service("window", "SwitchWorkspace", [window.id, id])
        window.workspaceID = id
        try await present(window)
    }

    func present(_ window: WorkspaceWindow) async throws {
        let ws = try await object("workspace:" + window.workspaceID)
        // Go discards an unnamed workspace when its window switches away.
        if (ws["name"] as? String ?? "").isEmpty || (ws["icon"] as? String ?? "").isEmpty ||
            (ws["color"] as? String ?? "").isEmpty {
            let name = ws["name"] as? String ?? (workspaces.isEmpty ? "Workspace" : "Workspace " + String(workspaces.count + 1))
            _ = try await client.service("workspace", "UpdateWorkspace", [window.workspaceID, name, "", "", true])
        }
        window.host.widgetsVisible = (ws["meta"] as? ToolData)?["layout:widgetsvisible"] as? Bool == true
        window.host.configureWidgets(Self.widgets, workspaceID: window.workspaceID)
        window.tabIDs = ws["tabids"] as? [String] ?? []
        let records = try await objects(window.tabIDs.map { "tab:" + $0 })
        for tab in records {
            if let id = tab["oid"] as? String { names[id] = tab["name"] as? String }
        }
        try await refreshWorkspaces()
        if let id = ws["activetabid"] as? String, window.tabIDs.contains(id) {
            try await activate(id, in: window, persist: false)
        } else if let first = window.tabIDs.first {
            try await activate(first, in: window)
        } else {
            try await newTab(in: window)
        }
    }

    func newTab(in window: WorkspaceWindow) async throws {
        guard let id = try await client.service("workspace", "CreateTab", [window.workspaceID, "", true]) as? String else {
            throw Self.failure("Could not create tab")
        }
        window.tabIDs.append(id)
        try await activate(id, in: window, persist: false)
    }

    func activate(_ id: String, in window: WorkspaceWindow, persist: Bool = true, approvedRemoval: String? = nil) async throws {
        guard window.tabIDs.contains(id) else { throw Self.failure("Tab does not belong to this workspace") }
        if persist { _ = try await client.service("workspace", "SetActiveTab", [window.workspaceID, id]) }
        let tab = try await load(id, in: window, approvedRemoval: approvedRemoval)
        if let old = window.active, old !== tab, old.multiInput { old.setMultiInput(false) }
        if window.active !== tab { ToolPanels.shared.dismiss(in: window) }
        window.active = tab
        window.host.show(tab)
        updateTitles(window)
        recentTabs.removeAll { $0 == id }
        recentTabs.append(id)
        trimCache()
    }

    // Go retains the PTY and its output. Release idle renderers first and
    // preserve tools with unsaved state and terminals that must answer queries.
    func trimCache(limit: Int? = nil) {
        let perWindow = Self.settings["window:maxtabcachesize"] as? Int ?? 10
        let maximum = limit ?? min(64, max(1, perWindow)) * max(1, windows.count)
        guard tabs.count > maximum else { return }
        let visible = Set(windows.values.compactMap { $0.active?.id })
        for id in recentTabs where !visible.contains(id) {
            guard let tab = tabs[id], tab.panes.values.allSatisfy({ $0.apps.isEmpty && $0.terminal?.canSuspend == true }) else { continue }
            discard(tab, keepName: true)
            if tabs.count <= maximum { break }
        }
    }

    func updateTitles(_ window: WorkspaceWindow) {
        guard let tab = window.active else { return }
        for pane in tab.panes.values { pane.updateTitle() }
        let pane = tab.focusedPane
        window.title = pane?.terminal?.windowTitle ?? ("GenieTerm — " + (pane?.title ?? "Workspace"))
        let labels = window.tabIDs.map { id -> String in
            let name = names[id] ?? "Tab"
            let title = tabs[id]?.focusedPane?.title ?? "Terminal"
            return name.range(of: "^T[0-9]+$", options: .regularExpression) != nil ? name + "  " + title : name
        }
        let symbols = window.tabIDs.map { id -> String in
            guard let item = tabs[id] else { return "terminal" }
            return item.panes.count > 1 ? "rectangle.split.2x1" : item.focusedPane?.symbol ?? "terminal"
        }
        window.host.updateTabs(ids: window.tabIDs, titles: labels, selected: tab.id, symbols: symbols)
    }

    func tabName(_ tab: WorkspaceTab) -> String { names[tab.id] ?? "Tab" }

    private func load(_ id: String, in window: WorkspaceWindow, approvedRemoval: String? = nil) async throws -> WorkspaceTab {
        var record = try await object("tab:" + id)
        if (record["blockids"] as? [String] ?? []).isEmpty {
            _ = try await client.rpc("createblock", ["tabid": id, "focused": true, "blockdef": ["meta": ["view": "term", "controller": "shell"]]])
            record = try await object("tab:" + id)
        }
        guard let layoutID = record["layoutstate"] as? String, let blockIDs = record["blockids"] as? [String] else {
            throw Self.failure("Missing layout or block list for tab " + id)
        }
        names[id] = record["name"] as? String
        let data = try await object("layout:" + layoutID)
        let actions = data["pendingbackendactions"] as? [[String: Any]] ?? []
        let tab: WorkspaceTab
        if let existing = tabs[id] { tab = existing }
        else {
            tab = WorkspaceTab(id: id, workspaceID: window.workspaceID, layoutID: layoutID, state: data)
            tabs[id] = tab
            tab.onResize = { [weak self, weak tab] in
                if let self, let tab { self.enqueue { try await self.saveLayout(tab) } }
            }
            client.registerRoute("tab:" + id)
        }
        let changed = Set(tab.panes.keys) != Set(blockIDs) || !actions.isEmpty
        if changed || tab.view == nil {
            let records = try await objects(blockIDs.map { "block:" + $0 })
            tab.layout.reconcile(actions: actions, blocks: blockIDs)
            for item in records {
                guard let bid = item["oid"] as? String else { continue }
                if let pane = tab.panes[bid] { update(pane, object: item) }
                else { try mount(item, id: bid, in: tab, frame: window.host.paneFrame) }
            }
            if let approvedRemoval, !blockIDs.contains(approvedRemoval) { dispose(approvedRemoval, from: tab) }
            await reviewBackendRemoval(tab.panes.keys.filter { !blockIDs.contains($0) }, from: tab)
            tab.rebuild()
            try await saveLayout(tab, state: data)
        }
        return tab
    }

    func saveLayout(_ tab: WorkspaceTab, state: [String: Any]? = nil) async throws {
        guard tabs[tab.id] === tab else { return }
        var record: [String: Any]
        if let state { record = state }
        else {
            record = try await object("layout:" + tab.layoutID)
            if let pending = record["pendingbackendactions"] as? [Any], !pending.isEmpty {
                refreshSoon(tab.id)
                return
            }
        }
        tab.layout.write(into: &record)
        _ = try await client.service("object", "UpdateObject", [record, false])
    }

    func mount(_ item: [String: Any], id: String, in tab: WorkspaceTab, frame: NSRect) throws {
        let meta = item["meta"] as? [String: Any] ?? [:]
        let body: NSView
        let open = opener(tabID: tab.id, blockID: id)
        if meta["view"] as? String == "term" {
            let terminal = TerminalView(frame: frame)
            configure(terminal, meta: meta)
            terminal.openLink = { [weak self, weak tab] text in
                guard let self, let pane = tab?.panes[id] else { return }
                ToolContext(client: self.client, terminal: pane.terminal, block: pane.object, open: open)
                    .openTarget(text, forward: Self.preferences.resolve(pane.meta)["term:forwardoffer"] as? Bool != false)
            }
            terminal.titleChanged = { [weak self, weak tab] in
                if let self, let tab, let window = self.window(for: tab.workspaceID) { self.updateTitles(window) }
            }
            terminal.presentTool = { [weak self, weak tab] action in
                guard let self, let pane = tab?.panes[id] else { return }
                showTool(action, client: self.client, terminal: pane.terminal, block: pane.object, open: open)
            }
            terminal.fontSizeChanged = { [weak self] size in
                guard let self else { return }
                self.enqueue {
                    _ = try await self.client.service("object", "UpdateObjectMeta", ["block:" + id, ["term:fontsize": size]])
                }
            }
            try terminal.open(client: client, tabID: tab.id, block: item)
            body = terminal
        } else {
            body = makeToolView(client: client, block: item, open: open)
        }
        client.registerRoute("feblock:" + id)
        let pane = BlockPane(id: id, object: item, body: body)
        pane.move = { [weak self, weak tab] source, position in
            guard let self, let tab else { return }
            self.enqueue { try await self.movePane(source, to: id, position: position, in: tab) }
        }
        tab.panes[id] = pane
        if pane.terminal != nil, item["subblockids"] != nil { enqueue { await self.reconcileApps(pane) } }
    }

    func inheritedFontSize(_ meta: ToolData) -> Double {
        Self.preferences.resolve(["connection": meta["connection"] ?? ""])["term:fontsize"] as? Double ?? 14
    }

    private func configure(_ terminal: TerminalView, meta: [String: Any]) {
        terminal.configure(settings: Self.preferences.resolve(meta), themes: Self.themes)
    }

    func update(_ pane: BlockPane, object: [String: Any]) {
        guard (object["version"] as? Int ?? 0) >= (pane.object["version"] as? Int ?? 0) else { return }
        let oldMode = pane.meta["term:mode"] as? String
        pane.object = object
        if pane.terminal != nil, oldMode != pane.meta["term:mode"] as? String ||
           AppSlot.allCases.contains(where: { pane.linkedApp($0) != pane.apps[$0]?.id }) {
            enqueue { await self.reconcileApps(pane) }
        }
        if let terminal = pane.terminal { configure(terminal, meta: pane.meta) }
        pane.lifecycle?.updateBlock(object)
        pane.updateTitle()
    }

    private func applyAppearance() {
        WorkspaceHost.setIcon(Self.settings)
        switch Self.settings["app:theme"] as? String {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "system": NSApp.appearance = nil
        default: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func applySettings() {
        applyAppearance()
        NativeUpdater.shared.configure()
        for window in windows.values {
            window.host.configure(Self.settings)
            window.host.configureWidgets(Self.widgets, workspaceID: window.workspaceID)
        }
        for tab in tabs.values {
            for pane in tab.panes.values { update(pane, object: pane.object) }
        }
        enqueue { self.trimCache() }
    }

    private func unmount(_ id: String, from tab: WorkspaceTab) -> BlockPane? {
        guard let pane = tab.panes.removeValue(forKey: id) else { return nil }
        for slot in Array(pane.apps.keys) { removeApp(slot, from: pane) }
        pane.removeFromSuperview()
        client.unregisterRoute("feblock:" + id)
        return pane
    }

    func dispose(_ id: String, from tab: WorkspaceTab) {
        unmount(id, from: tab)?.lifecycle?.dispose()
    }

    private func reviewBackendRemoval(_ ids: [String], from tab: WorkspaceTab) async {
        for id in ids {
            guard let pane = tab.panes[id], let tool = pane.body as? NativeToolView else {
                dispose(id, from: tab)
                continue
            }
            let review = CloseReview()
            defer { review.finish() }
            if await tool.canClose(review) { dispose(id, from: tab); continue }

            // The block is already gone on the server. Keep the live editor or download
            // in its own window so the user can finish without a dangling workspace route.
            guard unmount(id, from: tab) != nil else { continue }
            tool.detachFromBlock()
            tool.removeFromSuperview()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(640, tool.bounds.width), height: max(420, tool.bounds.height)),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = ((tool as? NativeFilesView)?.location.name ?? pane.title) + " — Block closed"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = tool
            retainedTools[window] = tool
            window.center()
            window.makeKeyAndOrderFront(nil)
            tool.focus()
        }
    }

    private func closeRetainedTool(_ window: NSWindow) {
        retainedTools.removeValue(forKey: window)?.dispose()
        ToolPanels.shared.dismiss(in: window)
        window.delegate = nil
        window.close()
    }

    func discard(_ tab: WorkspaceTab, keepName: Bool = false) {
        tab.view?.removeFromSuperview()
        for id in Array(tab.panes.keys) { dispose(id, from: tab) }
        client.unregisterRoute("tab:" + tab.id)
        tabs[tab.id] = nil
        recentTabs.removeAll { $0 == tab.id }
        if !keepName { names[tab.id] = nil }
    }

    func canClose(_ review: CloseReview, workspace: String? = nil) async -> Bool {
        for tab in Array(tabs.values) where workspace == nil || tab.workspaceID == workspace {
            if await !tab.canClose(review) { return false }
        }
        if workspace == nil {
            for tool in Array(retainedTools.values) {
                if await !tool.canClose(review) { return false }
            }
        }
        return true
    }

    func confirmClosing(_ panes: [BlockPane], title: String, key: String, always: Bool = false) -> Bool {
        // window:confirmclose and tab:confirmclose are omitted when false.
        guard Self.settings[key] as? Bool ?? (key == "app:confirmquit") else { return true }
        let busy = panes.filter {
            guard let grid = $0.terminal?.currentGrid(), grid.exit == nil else { return false }
            return grid.altscreen || grid.latest?.running == true
        }
        guard !busy.isEmpty || always else { return true }
        let message = busy.isEmpty ? "The tab and its blocks will be removed." :
            "Work is still running in " + String(busy.count) + (busy.count == 1 ? " terminal." : " terminals.")
        return confirmAction(title, message)
    }

    private var quittingLastWindow = false
    func confirmQuitActivity(checkActivity: Bool) -> Bool {
        let key = quittingLastWindow ? "window:confirmclose" : "app:confirmquit"
        if checkActivity && !confirmClosing(tabs.values.flatMap { $0.panes.values }, title: "Quit GenieTerm?", key: key) {
            return false
        }
        return true
    }

    func stop() async {
        stopping = true
        await tail?.value
        client.handleRequest = nil
        observers.forEach(client.removeObserver)
        observers.removeAll()
        for window in windows.values {
            frameWrites[window.id]?.cancel()
            try? await saveFrame(window)
            ToolPanels.shared.dismiss(in: window)
            window.delegate = nil
            window.orderOut(nil)
        }
        for tab in Array(tabs.values) { discard(tab) }
        for window in Array(retainedTools.keys) { closeRetainedTool(window) }
        windows.removeAll()
    }

    func remove(_ window: WorkspaceWindow) {
        ToolPanels.shared.dismiss(in: window)
        frameWrites.removeValue(forKey: window.id)?.cancel()
        for tab in Array(tabs.values) where tab.workspaceID == window.workspaceID { discard(tab) }
        windows[window.id] = nil
        recentWindows.removeAll { $0 == window.id }
        window.delegate = nil
        window.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let tool = retainedTools[sender] {
            enqueue {
                guard self.retainedTools[sender] === tool else { return }
                let review = CloseReview()
                defer { review.finish() }
                if await tool.canClose(review) { self.closeRetainedTool(sender) }
            }
            return false
        }
        guard let window = sender as? WorkspaceWindow else { return true }
        if windows.count == 1, retainedTools.isEmpty, Self.settings["window:savelastwindow"] as? Bool == true {
            quittingLastWindow = true
            NSApp.terminate(nil)
            quittingLastWindow = false
            return false
        }
        enqueue {
            guard self.windows[window.id] != nil else { return }
            let ws = try await self.object("workspace:" + window.workspaceID)
            let saved = (ws["name"] as? String)?.isEmpty == false && (ws["icon"] as? String)?.isEmpty == false
            var warnings = [String]()
            if !saved {
                if Self.settings["window:confirmclose"] as? Bool == true, window.tabIDs.count > 1 {
                    warnings.append("Closing this window will delete its unsaved tabs.")
                }
                let count = try await self.client.rpc("durablejobcount", ["workspaceid": window.workspaceID]) as? Int ?? 0
                if count > 0 {
                    warnings.append("This will stop \(count) durable SSH \(count == 1 ? "session" : "sessions") and their programs.")
                }
            }
            let panes = self.tabs.values.filter { $0.workspaceID == window.workspaceID }.flatMap { $0.panes.values }
            let confirmed = warnings.isEmpty
                ? self.confirmClosing(panes, title: "Close this window?", key: "window:confirmclose")
                : confirmAction("Close this window?", warnings.joined(separator: "\n\n"))
            let review = CloseReview()
            defer { review.finish() }
            guard confirmed, await self.canClose(review, workspace: window.workspaceID) else { return }
            _ = try await self.client.service("window", "CloseWindow", [window.id, true])
            self.remove(window)
            if !self.hasOpenWindows {
                // A floating tool window can prevent AppKit's last-window callback.
                // Schedule termination outside this queue so stop() can await it.
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        }
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? WorkspaceWindow else { return }
        recentWindows.removeAll { $0 == window.id }
        recentWindows.append(window.id)
        window.refreshKeyChrome()
        resume(window)
        enqueue {
            if self.windows[window.id] != nil { _ = try await self.client.service("client", "FocusWindow", [window.id]) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? WorkspaceWindow { window.refreshKeyChrome() }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        if let window = notification.object as? WorkspaceWindow { window.host.needsLayout = true }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if let window = notification.object as? WorkspaceWindow { window.host.needsLayout = true }
    }

    private func resume(_ window: WorkspaceWindow) {
        if let tab = window.active {
            for pane in tab.panes.values where pane.window === window { pane.terminal?.resumeDisplay() }
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if let window = notification.object as? WorkspaceWindow { resume(window) }
    }

    func windowDidMove(_ notification: Notification) { windowDidResize(notification) }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? WorkspaceWindow,
              !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        frameWrites[window.id]?.cancel()
        frameWrites[window.id] = Task {
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            enqueue { if self.windows[window.id] != nil { try await self.saveFrame(window) } }
        }
    }

    private func saveFrame(_ window: WorkspaceWindow) async throws {
        guard !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        let frame = window.frame
        _ = try await client.service("window", "SetWindowPosAndSize",
            [window.id, ["x": Int(frame.minX), "y": Int(frame.minY)], ["width": Int(frame.width), "height": Int(frame.height)]])
    }

    private func updated(_ change: [String: Any]) {
        guard let id = change["oid"] as? String else { return }
        let obj = change["obj"] as? [String: Any]
        switch change["otype"] as? String {
        case "block":
            if let obj, (obj["parentoref"] as? String)?.hasPrefix("block:") == true {
                embedded(id)?.view.updateBlock(obj)
                return
            }
            guard let tab = tabs.values.first(where: { $0.panes[id] != nil }), let pane = tab.panes[id], let obj else { return }
            let meta = obj["meta"] as? [String: Any] ?? [:]
            if meta["view"] as? String != pane.meta["view"] as? String {
                enqueue {
                    let review = CloseReview()
                    defer { review.finish() }
                    guard tab.panes[id] === pane, await pane.lifecycle?.canClose(review) != false else { return }
                    self.dispose(id, from: tab)
                    self.refreshSoon(tab.id)
                }
            } else {
                let before = pane.title
                update(pane, object: obj)
                if before != pane.title, let window = window(for: tab.workspaceID) { updateTitles(window) }
            }
        case "layout":
            if let pending = obj?["pendingbackendactions"] as? [Any], !pending.isEmpty,
               let tab = tabs.values.first(where: { $0.layoutID == id }) { refreshSoon(tab.id) }
        case "tab":
            if let name = obj?["name"] as? String, name != names[id] {
                names[id] = name
                if let window = windows.values.first(where: { $0.tabIDs.contains(id) }) { updateTitles(window) }
            }
            if let tab = tabs[id], let ids = obj?["blockids"] as? [String], Set(ids) != Set(tab.panes.keys) { refreshSoon(id) }
        case "workspace":
            if let window = window(for: id), let obj {
                window.host.widgetsVisible = (obj["meta"] as? ToolData)?["layout:widgetsvisible"] as? Bool == true
                if obj["tabids"] as? [String] != window.tabIDs || obj["activetabid"] as? String != window.active?.id {
                    refreshSoon(id)
                }
            }
        default: break
        }
    }

    private func refreshSoon(_ id: String) {
        guard pendingRefresh.insert(id).inserted else { return }
        enqueue {
            self.pendingRefresh.remove(id)
            if id == "workspaces" { try await self.refreshWorkspaces(); return }
            if let window = self.window(for: id) {
                let ws = try await self.object("workspace:" + id)
                if ws["tabids"] as? [String] != window.tabIDs || ws["activetabid"] as? String != window.active?.id {
                    for tid in window.tabIDs where !(ws["tabids"] as? [String] ?? []).contains(tid) {
                        if let tab = self.tabs[tid] {
                            await self.reviewBackendRemoval(Array(tab.panes.keys), from: tab)
                            self.discard(tab)
                        }
                    }
                    try await self.present(window)
                }
            } else if let tab = self.tabs[id], let window = self.window(for: tab.workspaceID), window.active === tab {
                let previous = tab.view
                do { _ = try await self.load(id, in: window) }
                catch {
                    // A tab update can arrive before the workspace announces its removal.
                    let ws = try await self.object("workspace:" + tab.workspaceID)
                    guard let current = ws["tabids"] as? [String], !current.contains(id) else { throw error }
                    self.refreshSoon(tab.workspaceID)
                    return
                }
                if previous !== tab.view || tab.view?.window == nil { window.host.show(tab); self.updateTitles(window) }
            }
        }
    }

    private func serverEvent(_ event: [String: Any]) {
        switch event["eventtype"] as? String {
        case "electron:updateactivetab":
            if let id = (event["data"] as? [String: Any])?["workspaceid"] as? String { refreshSoon(id) }
        case "electron:closewindow":
            if let id = event["data"] as? String {
                enqueue {
                    guard let window = self.windows[id] else { return }
                    for tab in Array(self.tabs.values) where tab.workspaceID == window.workspaceID {
                        await self.reviewBackendRemoval(Array(tab.panes.keys), from: tab)
                    }
                    self.remove(window)
                }
            }
        default: break
        }
    }
}
