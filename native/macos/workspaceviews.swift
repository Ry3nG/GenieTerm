// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@MainActor
protocol NativeBlockLifecycle: AnyObject {
    func canClose() -> Bool
    func dispose()
    func focus()
    func updateBlock(_ block: [String: Any])
}

extension NativeBlockLifecycle {
    func canClose() -> Bool { true }
    func dispose() {}
    func focus() {}
    func updateBlock(_ block: [String: Any]) {}
}

extension TerminalView: NativeBlockLifecycle {
    func dispose() { close() }
    func focus() {
        window?.makeFirstResponder(self)
        resumeDisplay()
    }
}

final class BlockPane: NSView {
    let id: String
    var object: [String: Any]
    let body: NSView
    var apps: [AppSlot: EmbeddedApp] = [:]
    var lifecycle: NativeBlockLifecycle? { body as? NativeBlockLifecycle }
    var terminal: TerminalView? { body as? TerminalView }
    var meta: [String: Any] { object["meta"] as? [String: Any] ?? [:] }
    var title: String {
        if let terminal { return terminal.tabTitle }
        if let path = meta["file"] as? String { return (path as NSString).lastPathComponent }
        if let url = meta["url"] as? String, let host = URL(string: url)?.host { return host }
        return (meta["view"] as? String ?? "Block").capitalized
    }
    var bordered = false { didSet { needsLayout = true; needsDisplay = true } }
    var focused = false { didSet { if oldValue != focused { needsDisplay = true } } }
    private let grip = PaneGrip(labelWithString: "")
    private var dropEdge: String? { didSet { if oldValue != dropEdge { needsDisplay = true } } }
    var move: ((String, String) -> Void)?

    init(id: String, object: [String: Any], body: NSView) {
        self.id = id
        self.object = object
        self.body = body
        super.init(frame: body.frame)
        addSubview(body)
        grip.font = .systemFont(ofSize: 11, weight: .medium)
        grip.lineBreakMode = .byTruncatingTail
        grip.toolTip = "Drag to a pane edge to split, or its center to swap"
        grip.isHidden = true
        addSubview(grip)
        registerForDraggedTypes([PaneGrip.type])
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        let inset: CGFloat = bordered ? 2 : 0
        let header: CGFloat = bordered ? 21 : 0
        grip.isHidden = !bordered
        grip.frame = NSRect(x: 8, y: bounds.height - 19, width: max(0, bounds.width - 16), height: 16)
        updateTitle()
        layoutContent(NSRect(x: inset, y: inset, width: max(0, bounds.width - 2 * inset),
                            height: max(0, bounds.height - 2 * inset - header)))
    }
    func updateTitle() {
        guard bordered else { return }
        let broadcasting = terminal?.inputPeers != nil
        grip.textColor = broadcasting ? .systemOrange : .labelColor
        grip.stringValue = (broadcasting ? "⠿  Multi-input · " : "⠿  ") + title
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bordered else { return }
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        if focused || dropEdge == "center" {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
        if let edge = dropEdge, edge != "center" {
            let edges: [String: CGRectEdge] = ["left": .minXEdge, "right": .maxXEdge, "up": .maxYEdge, "down": .minYEdge]
            NSColor.controlAccentColor.setFill()
            bounds.divided(atDistance: 2, from: edges[edge] ?? .minXEdge).slice.fill()
        }
    }
    func focus() {
        if let inlineApp { inlineApp.view.focus() }
        else if let lifecycle { lifecycle.focus() }
        else { window?.makeFirstResponder(body) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let source = sender.draggingSource as? PaneGrip, source.window === window,
              source.superview !== self else { return [] }
        let p = convert(sender.draggingLocation, from: nil)
        let x = p.x / max(1, bounds.width), y = p.y / max(1, bounds.height)
        if min(x, 1 - x, y, 1 - y) >= 0.25 { dropEdge = "center" }
        else if abs(x - 0.5) > abs(y - 0.5) { dropEdge = x < 0.5 ? "left" : "right" }
        else { dropEdge = y < 0.5 ? "down" : "up" }
        return .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropEdge = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropEdge = nil }
        guard let source = sender.draggingSource as? PaneGrip, source.window === window,
              let pane = source.superview as? BlockPane, let dropEdge, let move else { return false }
        move(pane.id, dropEdge)
        return true
    }
}

private final class PaneGrip: NSTextField, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("dev.ry3ng.genieterm.pane")
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { (superview as? BlockPane)?.focus() }
    override func mouseDragged(with event: NSEvent) {
        guard let image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil) else { return }
        let data = NSPasteboardItem()
        data.setString("pane", forType: Self.type)
        let item = NSDraggingItem(pasteboardWriter: data)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 12, width: 32, height: 24), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

@MainActor
final class WorkspaceTab {
    let id: String
    let workspaceID: String
    let layoutID: String
    var panes: [String: BlockPane] = [:]
    var layout: PaneLayout
    var focusedPane: BlockPane? { layout.focused?.blockID.flatMap { panes[$0] } }
    var view: NSView?
    var onResize: (() -> Void)?
    private(set) var multiInput = false

    init(id: String, workspaceID: String, layoutID: String, state: [String: Any]) {
        self.id = id
        self.workspaceID = workspaceID
        self.layoutID = layoutID
        layout = PaneLayout(state)
    }

    func rebuild() {
        if multiInput { setMultiInput(false) }
        func makeView(_ node: PaneNode) -> NSView {
            if let id = node.blockID, let pane = panes[id] {
                pane.removeFromSuperview()
                pane.bordered = layout.zoomedID == nil && panes.count > 1
                pane.focused = id == focusedPane?.id
                return pane
            }
            let split = PaneSplit(node: node) { [weak self] in self?.onResize?() }
            for child in node.children { split.addSubview(makeView(child)) }
            return split
        }
        view?.removeFromSuperview()
        view = layout.visibleRoot.map(makeView)
    }

    func canClose() -> Bool { panes.values.allSatisfy { $0.lifecycle?.canClose() != false } }

    func setMultiInput(_ enabled: Bool) {
        let terminals = panes.values.filter { $0.terminal != nil }
        multiInput = enabled && terminals.count >= 2 && layout.zoomedID == nil
        for pane in terminals {
            guard let terminal = pane.terminal else { continue }
            if multiInput {
                terminal.inputPeers = { [weak self, weak terminal] in
                    guard let source = terminal, let window = source.window, source.screen?.exit == nil else { return [] }
                    return self?.panes.values.compactMap(\.terminal).filter { $0 !== source && $0.window === window } ?? []
                }
            } else { terminal.inputPeers = nil }
            pane.updateTitle()
        }
    }
}

final class WorkspaceWindow: NSWindow {
    let id: String
    var workspaceID: String
    var tabIDs = [String]()
    var active: WorkspaceTab?
    let host: WorkspaceHost

    init(id: String, workspaceID: String, state: [String: Any]) {
        self.id = id
        self.workspaceID = workspaceID
        let area = NSRect(x: 0, y: 0, width: 1050, height: 680)
        host = WorkspaceHost(frame: area)
        super.init(contentRect: area, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        title = "GenieTerm Native"
        isReleasedWhenClosed = false
        minSize = NSSize(width: 380, height: 220)
        tabbingMode = .disallowed
        contentView = host
        if let pos = state["pos"] as? [String: Double], let size = state["winsize"] as? [String: Double],
           let width = size["width"], width >= minSize.width, let height = size["height"], height >= minSize.height {
            let saved = NSRect(x: pos["x"] ?? 0, y: pos["y"] ?? 0, width: width, height: height)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(saved) }) {
                setFrame(constrainFrameRect(saved, to: screen), display: false)
                return
            }
        }
        center()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown, let tab = active {
            for pane in tab.panes.values where pane.window === self &&
                pane.bounds.contains(pane.convert(event.locationInWindow, from: nil)) {
                if pane.id != tab.focusedPane?.id { host.action?("focus-pane", pane.id) }
                break
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        if flags == [.control, .shift] {
            let actions: [UInt16: String] = [4: "focus-left", 38: "focus-down", 40: "focus-up", 37: "focus-right", 34: "multi-input"]
            if let action = actions[event.keyCode] { host.action?(action, ""); return true }
            let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            if let index = digits.firstIndex(of: event.keyCode) { host.action?("pane-number", String(index)); return true }
        }
        if flags == .command, firstResponder is TerminalView {
            if event.keyCode == 33 { host.action?("previous-tab", ""); return true }
            if event.keyCode == 30 { host.action?("next-tab", ""); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class WorkspaceHost: NSView {
    var action: ((String, String) -> Void)?
    var reorder: ((String, String) -> Void)?
    private let workspaces = NSPopUpButton(frame: .zero, pullsDown: false)
    private let segments = TabStrip()
    private let tabPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let add = NSButton(title: "+", target: nil, action: nil)
    private let tools = NSPopUpButton(frame: .zero, pullsDown: true)
    private var shown: NSView?
    private var tabIDs = [String]()
    private var sidebar: TabSidebar?
    private var gap: CGFloat = 3
    private static var icon = "default"
    var hidesBar = false { didSet { if hidesBar != oldValue { needsLayout = true } } }
    var paneFrame: NSRect {
        if hidesBar { return bounds }
        if sidebar != nil {
            let width = min(200, max(136, floor(bounds.width / 4)))
            return NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        }
        return NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 36))
    }

    static func setIcon(_ settings: ToolData) {
        let name = settings["app:icon"] as? String ?? "default"
        guard name != icon else { return }
        icon = name
        if ["black", "white"].contains(name),
           let url = Bundle.main.url(forResource: "genieterm-logo-" + name, withExtension: "png") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        } else { NSApp.applicationIconImage = nil }
    }

    func configure(_ settings: ToolData) {
        hidesBar = settings["app:hidetabbar"] as? Bool == true
        gap = CGFloat(max(0, min(32, settings["window:tilegapsize"] as? Int ?? 3)))
        (shown as? PaneSplit)?.setGap(gap)
        let left = settings["app:tabbar"] as? String == "left" && !hidesBar
        if left && sidebar == nil {
            let list = TabSidebar(frame: .zero)
            list.open = { [weak self] in self?.action?("tab", $0) }
            list.move = { [weak self] in self?.reorder?($0, $1) }
            list.update(ids: tabIDs, titles: tabPicker.itemTitles, selected: tabPicker.indexOfSelectedItem)
            addSubview(list)
            sidebar = list
        } else if !left {
            sidebar?.removeFromSuperview()
            sidebar = nil
        }
        needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for control in [workspaces, segments, tabPicker, add, tools] as [NSControl] {
            control.target = self
            addSubview(control)
        }
        segments.segmentDistribution = .fillEqually
        segments.segmentStyle = .rounded
        segments.trackingMode = .selectOne
        segments.action = #selector(selectSegment(_:))
        segments.reorder = { [weak self] from, to in
            guard let self, self.tabIDs.indices.contains(from), self.tabIDs.indices.contains(to) else { return }
            self.reorder?(self.tabIDs[from], self.tabIDs[to])
        }
        segments.setAccessibilityLabel("Tabs")
        tabPicker.setAccessibilityLabel("Tabs")
        tabPicker.action = #selector(selectTab(_:))
        workspaces.setAccessibilityLabel("Workspace")
        workspaces.action = #selector(selectWorkspace(_:))
        add.action = #selector(newTab(_:))
        add.toolTip = "New Tab (⌘T)"
        add.setAccessibilityLabel("New Tab")
        add.bezelStyle = .rounded
        tools.addItem(withTitle: "Tools")
        for (title, action) in [("New Terminal", "terminal"), ("Split Right", "split-right"), ("Split Down", "split-down"),
                                ("Files", "files"), ("Editor", "editor"), ("Browser", "browser"), ("Host", "host"),
                                ("Connect to SSH…", "ssh"), ("AI", "ai"), ("History", "history"), ("Sessions", "sessions"),
                                ("Command Palette…", "palette"), ("Settings…", "settings"), ("Quick Start", "help")] {
            tools.addItem(withTitle: title)
            tools.lastItem?.representedObject = action
        }
        tools.action = #selector(openTool(_:))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let area = paneFrame
        if shown?.frame != area { shown?.frame = area }
        workspaces.isHidden = hidesBar
        add.isHidden = hidesBar
        tools.isHidden = hidesBar
        if let sidebar {
            segments.isHidden = true
            tabPicker.isHidden = true
            workspaces.frame = NSRect(x: 6, y: bounds.height - 31, width: area.minX - 12, height: 26)
            sidebar.frame = NSRect(x: 2, y: 36, width: area.minX - 4, height: max(0, bounds.height - 72))
            add.frame = NSRect(x: 6, y: 5, width: 38, height: 26)
            tools.frame = NSRect(x: 46, y: 5, width: area.minX - 52, height: 26)
            return
        }
        let y = area.maxY + 5
        let workspaceWidth = min(175, floor(bounds.width * 0.27))
        workspaces.frame = NSRect(x: 7, y: y, width: workspaceWidth, height: 26)
        let tabs = NSRect(x: workspaceWidth + 12, y: y, width: max(0, bounds.width - workspaceWidth - 146), height: 26)
        let narrow = tabs.width < CGFloat(tabIDs.count) * 68
        segments.isHidden = hidesBar || narrow
        tabPicker.isHidden = hidesBar || !narrow
        segments.frame = tabs
        tabPicker.frame = tabs
        add.frame = NSRect(x: tabs.maxX + 4, y: y, width: 38, height: 26)
        tools.frame = NSRect(x: tabs.maxX + 45, y: y, width: 81, height: 26)
    }

    func updateWorkspaces(_ entries: [(String, String)], activeID: String) {
        workspaces.removeAllItems()
        for (id, name) in entries {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = id
            workspaces.menu?.addItem(item)
            if id == activeID { workspaces.select(item) }
        }
        workspaces.menu?.addItem(.separator())
        for (label, command) in [("New Workspace…", "new-workspace"), ("Rename…", "rename-workspace"),
                                 ("Move Earlier", "workspace-earlier"), ("Move Later", "workspace-later"),
                                 ("Delete Workspace…", "delete-workspace")] {
            let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(command)
            workspaces.menu?.addItem(item)
        }
    }

    func updateTabs(ids: [String], titles: [String], selected: String) {
        tabIDs = ids
        segments.segmentCount = ids.count
        tabPicker.removeAllItems()
        for (index, title) in titles.enumerated() {
            segments.setLabel(title, forSegment: index)
            segments.setToolTip(title, forSegment: index)
            tabPicker.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        if let index = ids.firstIndex(of: selected) {
            segments.selectedSegment = index
            tabPicker.selectItem(at: index)
            sidebar?.update(ids: ids, titles: titles, selected: index)
        }
        needsLayout = true
    }

    func show(_ tab: WorkspaceTab) {
        if shown !== tab.view || shown?.superview !== self {
            if let terminal = window?.firstResponder as? TerminalView, terminal.hasMarkedText() {
                terminal.inputContext?.discardMarkedText()
                terminal.unmarkText()
            }
            if shown?.superview === self { shown?.removeFromSuperview() }
            shown = tab.view
            if let shown { addSubview(shown) }
        }
        needsLayout = true
        (shown as? PaneSplit)?.setGap(gap)
        layoutSubtreeIfNeeded()
        for pane in tab.panes.values where pane.window === window { pane.terminal?.resumeDisplay() }
        tab.focusedPane?.focus()
    }

    @objc private func selectWorkspace(_ sender: NSPopUpButton) {
        if let id = sender.selectedItem?.representedObject as? String { action?("workspace", id) }
        else if let command = sender.selectedItem?.identifier?.rawValue { action?(command, "") }
    }
    @objc private func selectSegment(_ sender: NSSegmentedControl) { action?("tab", tabIDs[sender.selectedSegment]) }
    @objc private func selectTab(_ sender: NSPopUpButton) { action?("tab", tabIDs[sender.indexOfSelectedItem]) }
    @objc private func newTab(_ sender: Any?) { action?("new-tab", "") }
    @objc private func openTool(_ sender: NSPopUpButton) {
        if let name = sender.selectedItem?.representedObject as? String { action?(name, "") }
    }
}

private final class TabSidebar: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let type = NSPasteboard.PasteboardType("dev.ry3ng.genieterm.tab")
    private var ids = [String]()
    private var titles = [String]()
    private var updating = false
    var open: ((String) -> Void)?
    var move: ((String, String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 28
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Tab")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Tabs")
        table.registerForDraggedTypes([type])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.allowsEmptySelection = false
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { nil }

    func update(ids: [String], titles: [String], selected: Int) {
        updating = true
        let changed = self.ids != ids || selected != table.selectedRow
        self.ids = ids
        self.titles = titles
        table.reloadData()
        if ids.indices.contains(selected) {
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            if changed { table.scrollRowToVisible(selected) }
        }
        updating = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { ids.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: titles[row])
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = titles[row]
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !updating && ids.indices.contains(table.selectedRow) { open?(ids[table.selectedRow]) }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(ids[row], forType: type)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        return operation == .above && info.draggingSource as? NSTableView === table ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        guard let id = info.draggingPasteboard.string(forType: type), let index = ids.firstIndex(of: id) else { return false }
        let destination = row > index ? row - 1 : row
        guard ids.indices.contains(destination), destination != index else { return false }
        move?(id, ids[destination])
        return true
    }
}

private final class TabStrip: NSSegmentedControl {
    var reorder: ((Int, Int) -> Void)?
    private var pressed: Int?
    private var previous = -1

    private func segment(_ event: NSEvent) -> Int {
        let point = convert(event.locationInWindow, from: nil)
        return min(segmentCount - 1, max(0, Int(point.x * CGFloat(segmentCount) / max(1, bounds.width))))
    }
    override func mouseDown(with event: NSEvent) {
        guard segmentCount > 0 else { return }
        previous = selectedSegment
        pressed = segment(event)
        selectedSegment = segment(event)
    }
    override func mouseDragged(with event: NSEvent) {
        if pressed != nil { selectedSegment = segment(event) }
    }
    override func mouseUp(with event: NSEvent) {
        guard let start = pressed else { return }
        pressed = nil
        let end = segment(event)
        selectedSegment = min(previous, segmentCount - 1)
        guard bounds.contains(convert(event.locationInWindow, from: nil)), start < segmentCount else { return }
        if start == end { selectedSegment = end; sendAction(action, to: target) }
        else { reorder?(start, end) }
    }
}
