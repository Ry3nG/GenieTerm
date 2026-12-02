// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import SwiftUI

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
    var commandDockHeight: CGFloat = 0
    var lifecycle: NativeBlockLifecycle? { body as? NativeBlockLifecycle }
    var terminal: TerminalView? { body as? TerminalView }
    var meta: [String: Any] { object["meta"] as? [String: Any] ?? [:] }
    private var kind: String { meta["view"] as? String ?? "" }
    var title: String {
        switch kind {
        case "host", "processviewer", "sysinfo": return "Host"
        case "preview", "codeeditor":
            if let path = meta["file"] as? String, !path.isEmpty {
                return (path as NSString).lastPathComponent
            }
            return kind == "preview" ? "Files" : "Editor"
        case "web", "webview":
            if let url = meta["url"] as? String, let name = URL(string: url)?.host, !name.isEmpty { return name }
            return "Browser"
        case "waveconfig": return "Settings"
        case "vdom": return "App"
        default:
            if let terminal, !terminal.tabTitle.isEmpty { return terminal.tabTitle }
            return kind.isEmpty || kind == "term" ? "Terminal" : kind.capitalized
        }
    }
    var symbol: String {
        switch kind {
        case "host", "processviewer", "sysinfo": return "server.rack"
        case "preview": return "folder"
        case "codeeditor": return "doc.text"
        case "web", "webview": return "globe"
        case "waveconfig": return "gearshape"
        case "vdom": return "square.stack"
        default: return "terminal"
        }
    }
    fileprivate var context: String {
        let remote = blockConnection(object)
        if let terminal {
            let directory = terminal.cwd
            let localPath = (directory as NSString).abbreviatingWithTildeInPath
            return remote.isEmpty ? localPath : remote + "  ·  " + directory
        }
        if !remote.isEmpty { return remote }
        return ["host", "sysinfo", "processviewer"].contains(kind) ? "Local" : ""
    }
    var bordered = false { didSet { needsLayout = true; needsDisplay = true } }
    var focused = false { didSet { if oldValue != focused { needsDisplay = true; grip.needsDisplay = true } } }
    private let grip = PaneGrip()
    private let split = ChromeButton("rectangle.split.2x1", "Split Right (⌘D)")
    private let zoom = ChromeButton("arrow.up.left.and.arrow.down.right", "Zoom Block (⌘M)")
    private let more = ChromeButton("ellipsis", "Block Actions")
    private let close = ChromeButton("xmark", "Close Block (⌘W)")
    private var dropEdge: String? { didSet { if oldValue != dropEdge { needsDisplay = true } } }
    var move: ((String, String) -> Void)?
    private var header: CGFloat { min(32, max(0, bounds.height - 30)) }

    init(id: String, object: [String: Any], body: NSView) {
        self.id = id
        self.object = object
        self.body = body
        super.init(frame: body.frame)
        wantsLayer = true
        canDrawSubviewsIntoLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
        addSubview(body)
        addSubview(grip)
        for button in [split, zoom, more, close] {
            addSubview(button)
            button.symbolSize = button === close ? 10 : 11
        }
        split.invoke = { [weak self] in self?.run("split-right") }
        zoom.invoke = { [weak self] in self?.run("zoom") }
        close.invoke = { [weak self] in self?.run("close-block") }
        more.invoke = { [weak self] in self?.showActions() }
        registerForDraggedTypes([PaneGrip.type])
    }
    required init?(coder: NSCoder) { nil }

    private func run(_ action: String) {
        guard let host = (window as? WorkspaceWindow)?.host else { return }
        host.action?("focus-pane", id)
        if let window, !ToolPanels.shared.isPresented(in: window) { focus() }
        host.action?(action, id)
    }
    private func showActions() {
        guard let window = window as? WorkspaceWindow, let tab = window.active else { return }
        window.host.action?("focus-pane", id)
        var rows = WorkspaceChoice.split
        if bordered || tab.layout.zoomedID != nil {
            rows.append(.init(group: "Layout", title: tab.layout.zoomedID == nil ? "Zoom Block" : "Restore Layout",
                              symbol: zoom.symbol, command: "zoom", shortcut: "⌘M"))
        }
        if terminal != nil {
            rows += [.files, .host, .ssh, .history,
                     .init(group: "Terminal", title: "Reconnect", symbol: "arrow.clockwise", command: "reconnect"),
                     .init(group: "Terminal", title: "Find in Terminal", symbol: "magnifyingglass", command: "search", shortcut: "⌘F"),
                     .init(group: "Terminal", title: "Multi-input", symbol: "keyboard", command: "multi-input", current: tab.multiInput)]
        }
        rows.append(.init(group: "Block", title: "Close Block", symbol: "xmark", command: "close-block", shortcut: "⌘W"))
        ToolPanels.shared.show("Block Actions", size: NSSize(width: 502, height: 485), in: self) { close in
            WorkspaceBrowser(entries: rows, close: close) { [weak self] command, _ in self?.run(command) }
        }
    }

    override func layout() {
        super.layout()
        let expanded = (window as? WorkspaceWindow)?.active?.layout.zoomedID != nil
        zoom.symbol = expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        zoom.describe(expanded ? "Restore Layout (⌘M)" : "Zoom Block (⌘M)")
        var x = bounds.width - 5
        for (button, visible) in [(close, bounds.width >= 155), (zoom, (bordered || expanded) && bounds.width >= 210),
                                  (more, bounds.width >= 60), (split, bounds.width >= 380)] {
            button.isHidden = !visible || header < 24
            if button.isHidden { continue }
            x -= 25
            button.frame = NSRect(x: x, y: bounds.height - header / 2 - 12, width: 24, height: 24)
        }
        grip.isHidden = header < 24
        grip.frame = NSRect(x: 1, y: bounds.height - header, width: max(0, x - 6), height: header)
        updateTitle()
        layoutContent(NSRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: max(0, bounds.height - header - 2)))
    }
    func updateTitle() {
        let label = title + (context.isEmpty ? "" : " · " + context)
        grip.toolTip = label + "\nDrag to move or swap this block"
        grip.setAccessibilityLabel(label)
        grip.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.panel.setFill()
        dirtyRect.fill()
        let active = (focused && bordered) || dropEdge == "center"
        layer?.borderWidth = 1
        layer?.borderColor = (active ? Chrome.accent : Chrome.line).cgColor
        Chrome.raised.setFill()
        NSRect(x: 0, y: bounds.height - header, width: bounds.width, height: header).fill()
        Chrome.line.withAlphaComponent(0.65).setFill()
        NSRect(x: 0, y: bounds.height - header - 1, width: bounds.width, height: 1).fill()
        if let edge = dropEdge, edge != "center" {
            let edges: [String: CGRectEdge] = ["left": .minXEdge, "right": .maxXEdge, "up": .maxYEdge, "down": .minYEdge]
            Chrome.accent.setFill()
            bounds.divided(atDistance: 3, from: edges[edge] ?? .minXEdge).slice.fill()
            layer?.borderColor = Chrome.accent.cgColor
        }
    }
    override var acceptsFirstResponder: Bool { true }
    func focus() {
        if let inlineApp { inlineApp.view.focus() }
        else if let lifecycle { lifecycle.focus() }
        else { window?.makeFirstResponder(body.acceptsFirstResponder ? body : self) }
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

private final class PaneGrip: NSView, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("dev.ry3ng.genieterm.pane")
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard let pane = superview as? BlockPane else { return }
        let multi = pane.terminal?.inputPeers != nil
        let tint = multi ? NSColor.systemOrange : (pane.focused ? Chrome.accent : Chrome.secondary)
        let y = bounds.midY
        Chrome.symbol(multi ? "dot.radiowaves.left.and.right" : pane.symbol, tint, x: 18, y: y)
        let context = pane.context
        let title = multi ? "Multi-input · " + pane.title : pane.title
        let available = bounds.width - 32
        let extra = context.isEmpty || available < 124 ? 0 : min(100, available * 0.38)
        let width = Chrome.label(title, multi ? tint : Chrome.text, x: 32, y: y,
                                 width: available - extra, weight: .semibold)
        if extra > 0 {
            let icon = blockConnection(pane.object).isEmpty ? (pane.terminal == nil ? "desktopcomputer" : "folder") : "arrow.left.arrow.right"
            Chrome.symbol(icon, Chrome.secondary, x: 32 + width + 17, y: y, size: 10)
            Chrome.label(context, Chrome.secondary, x: 32 + width + 29, y: y, width: available - width - 29,
                         size: 11.5, weight: .regular, truncation: .byTruncatingMiddle)
        }
    }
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
    private var settingsDrafts = [String: SettingsDraft]()

    func settingsDraft() -> SettingsDraft {
        if let current = settingsDrafts[workspaceID] { return current }
        let current = SettingsDraft()
        settingsDrafts[workspaceID] = current
        return current
    }

    init(id: String, workspaceID: String, state: [String: Any]) {
        self.id = id
        self.workspaceID = workspaceID
        let area = NSRect(x: 0, y: 0, width: 1050, height: 680)
        host = WorkspaceHost(frame: area)
        super.init(contentRect: area, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "GenieTerm"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = Chrome.canvas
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

    override func makeFirstResponder(_ candidate: NSResponder?) -> Bool {
        // A delayed editor or shell callback must not steal typing from a tool.
        // Allow AppKit field editors and system sheets to manage their own focus.
        if let view = candidate as? NSView, view.window === self,
           let surface = ToolPanels.shared.surface(in: self) {
            if let editor = view as? NSTextView, editor.isFieldEditor {
                return super.makeFirstResponder(candidate)
            }
            if view.isDescendant(of: host) && view !== surface && !view.isDescendant(of: surface) {
                return false
            }
            if view.isHiddenOrHasHiddenAncestor { return false }
        }
        return super.makeFirstResponder(candidate)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown,
           !ToolPanels.shared.isPresented(in: self), let tab = active {
            for pane in tab.panes.values where pane.window === self &&
                pane.bounds.contains(pane.convert(event.locationInWindow, from: nil)) {
                if pane.id != tab.focusedPane?.id { host.action?("focus-pane", pane.id) }
                // A read-only chart doesn't become first responder on click.
                // Never leave typing routed to a different terminal behind it.
                if let terminal = firstResponder as? TerminalView, pane.terminal !== terminal {
                    _ = makeFirstResponder(pane)
                }
                break
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "i",
           let review = ToolPanels.shared.surface(in: self)?.current?.reviewContext {
            review()
            return true
        }
        if flags == [.control, .shift], !ToolPanels.shared.isPresented(in: self) {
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
    private let workspaces = WorkspaceButton("square.stack.3d.up.fill", "Workspace")
    private var workspaceEntries: [(String, String)] = []
    private var workspaceID = ""
    private(set) var widgets: [WorkspaceWidget] = []
    private var rail: NSView?
    private var hideSidebar = false
    var widgetsVisible = false { didSet { if widgetsVisible != oldValue { updateRail() } } }
    private let tabs = NSScrollView()
    private let document = TabDocument()
    private var buttons = [TabButton]()
    private let allTabs = ChromeButton("chevron.down", "All Tabs")
    private let add = ChromeButton("plus", "New Tab (⌘T)")
    private let tools = ChromeButton("ellipsis", "Tools")
    private let update = ChromeButton("arrow.down.circle.fill", "GenieTerm update available")
    private var shortcuts: [ChromeButton] = []
    private var shown: NSView?
    private var selected = ""
    private var reveal = false
    private var sidebar = false
    private var gap: CGFloat = 6
    private static var icon = "default"
    var hidesBar = false { didSet { if hidesBar != oldValue { needsLayout = true } } }
    private var fullScreen: Bool { window?.styleMask.contains(.fullScreen) == true }
    private var topHeight: CGFloat { hidesBar ? (fullScreen ? 6 : 32) : 36 }
    var toolFrame: NSRect {
        var frame = paneFrame
        if frame.width < 380 {
            frame.origin.x = 6
            frame.size.width = max(0, bounds.width - 12)
        }
        return frame
    }
    var paneFrame: NSRect {
        let left: CGFloat = !hidesBar && sidebar ? min(206, max(134, floor(bounds.width / 4))) : 6
        return NSRect(x: left, y: 6, width: max(0, bounds.width - left - (rail == nil ? 6 : 60)), height: max(0, bounds.height - topHeight - 6))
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
        gap = CGFloat(max(0, min(32, settings["window:tilegapsize"] as? Int ?? 6)))
        (shown as? PaneSplit)?.setGap(gap)
        hideSidebar = settings["app:hidesidebar"] as? Bool == true
        sidebar = !hideSidebar && settings["app:tabbar"] as? String == "left"
        if (rail != nil) != (widgetsVisible && !hideSidebar) { updateRail() }
        reveal = true
        needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        tabs.drawsBackground = false
        tabs.automaticallyAdjustsContentInsets = false
        tabs.documentView = document
        tabs.setAccessibilityLabel("Tabs")
        addSubview(tabs)
        add.invoke = { [weak self] in self?.action?("new-tab", "") }
        tools.invoke = { [weak self] in self?.showTools() }
        update.invoke = { [weak self] in
            if let self { NativeUpdater.shared.show(in: self) }
        }
        allTabs.invoke = { [weak self] in self?.showTabs() }
        allTabs.symbolSize = 10
        workspaces.invoke = { [weak self] in self?.showWorkspaces() }
        for (symbol, label, command) in [
            ("gearshape", "Settings (⌘,)", "settings"), ("magnifyingglass", "Command Palette (⇧⌘P)", "palette"),
            ("clock.arrow.circlepath", "Command History", "history"), ("folder", "Files", "files"),
            ("server.rack", "Host Monitor", "host"), ("network", "Connect to SSH", "ssh")
        ] {
            let button = ChromeButton(symbol, label)
            button.invoke = { [weak self] in self?.action?(command, "") }
            shortcuts.append(button)
        }
        for button in [workspaces, add, allTabs, tools, update] + shortcuts { addSubview(button) }
    }

    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        Chrome.canvas.setFill()
        dirtyRect.fill()
    }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        let area = paneFrame
        if shown?.frame != area { shown?.frame = area }
        rail?.frame = NSRect(x: area.maxX + 4, y: area.minY, width: 52, height: area.height)
        for view in subviews {
            if view is ToolSurface { view.needsLayout = true }
            else if view !== shown && view !== rail { view.isHidden = hidesBar }
        }
        guard !hidesBar else { return }

        let y = bounds.height - 31.5
        let left: CGFloat = fullScreen ? 7 : 80
        let nameWidth = (workspaces.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let pickerWidth: CGFloat = bounds.width < 525 ? 44 : min(172, ceil(nameWidth) + 54)
        // A left-hand tab strip leaves space for more shortcuts. In either
        // layout keep at least one full tab and its overflow controls visible.
        let reserved: CGFloat = sidebar ? 76 : (bounds.width < 580 ? 190 : 275)
        let spare = bounds.width - left - pickerWidth - 6 - 8 - 32 - reserved
        let count = max(0, Int(spare / 32))
        var right = bounds.width - 8
        update.isHidden = NativeUpdater.shared.available == nil
        var actions = [tools] + shortcuts
        if !update.isHidden { actions.insert(update, at: max(1, min(count, actions.count))) }
        for (i, button) in actions.enumerated() {
            button.isHidden = i > count
            if button.isHidden { continue }
            right -= 32
            button.frame = NSRect(x: right, y: y, width: 30, height: 29)
        }
        workspaces.frame = NSRect(x: left, y: y, width: pickerWidth, height: 29)
        let x = workspaces.frame.maxX + 6
        let oldSize = tabs.frame.size
        if sidebar {
            tabs.frame = NSRect(x: 6, y: 6, width: area.minX - 12, height: area.height)
            document.frame = NSRect(x: 0, y: 0, width: tabs.bounds.width, height: CGFloat(buttons.count) * 34)
            for (i, button) in buttons.enumerated() {
                button.frame = NSRect(x: 0, y: i * 34, width: Int(tabs.bounds.width), height: 31)
            }
            allTabs.isHidden = document.frame.height <= tabs.bounds.height
            allTabs.frame = NSRect(x: x, y: y, width: 28, height: 29)
            add.frame = NSRect(x: allTabs.isHidden ? x : allTabs.frame.maxX, y: y, width: 30, height: 29)
        } else {
            // Bound tab width even in an almost empty window. Overflow remains
            // scrollable by trackpad and reachable through the All Tabs drawer.
            let n = CGFloat(max(1, buttons.count))
            let space = max(0, right - x - 48)
            let overflow = space < n * 114
            let step = min(184, max(114, floor(space / n)))
            tabs.frame = NSRect(x: x, y: y, width: min(n * step, max(0, space - (overflow ? 28 : 0))), height: 29)
            document.frame = NSRect(x: 0, y: 0, width: step * n, height: 29)
            for (i, button) in buttons.enumerated() {
                button.frame = NSRect(x: CGFloat(i) * step, y: 0, width: step - 4, height: 29)
            }
            allTabs.isHidden = !overflow
            allTabs.frame = NSRect(x: tabs.frame.maxX, y: y, width: 28, height: 29)
            add.frame = NSRect(x: overflow ? allTabs.frame.maxX : tabs.frame.maxX, y: y, width: 30, height: 29)
        }
        if reveal || oldSize != tabs.frame.size, let button = buttons.first(where: { $0.id == selected }) {
            document.scrollToVisible(button.frame)
            reveal = false
        }
    }

    func updateWorkspaces(_ entries: [(String, String)], activeID: String) {
        workspaceEntries = entries
        workspaceID = activeID
        let name = entries.first(where: { $0.0 == activeID })?.1 ?? "Workspace"
        workspaces.name = name
        workspaces.describe("Workspace · " + name)
        workspaces.needsDisplay = true
        needsLayout = true
    }

    private func browse(_ title: String, _ entries: [WorkspaceChoice], create: String? = nil, prompt: String = "Find an action") {
        ToolPanels.shared.show(title, size: NSSize(width: 566, height: 500), in: self) { close in
            WorkspaceBrowser(entries: entries, placeholder: prompt, create: create, close: close) { [weak self] command, id in
                self?.action?(command, id)
            }
        }
    }

    func showWorkspaces() {
        var rows = workspaceEntries.map { id, name in
            WorkspaceChoice(group: "Saved Workspaces", title: name, symbol: "square.stack.3d.up",
                            command: "workspace", value: id, current: workspaceID == id)
        }
        let group = "Current Workspace"
        rows.append(.init(group: group, title: "Rename Workspace", symbol: "pencil", command: "rename-workspace"))
        if let index = workspaceEntries.firstIndex(where: { $0.0 == workspaceID }) {
            if index > 0 { rows.append(.init(group: group, title: "Move Earlier", symbol: "arrow.up", command: "workspace-earlier")) }
            if index + 1 < workspaceEntries.count {
                rows.append(.init(group: group, title: "Move Later", symbol: "arrow.down", command: "workspace-later"))
            }
        }
        rows.append(.init(group: group, title: "Delete Workspace…", symbol: "trash", command: "delete-workspace"))
        browse("Workspaces", rows, create: "new-workspace", prompt: "Find a workspace or action")
    }

    func configureWidgets(_ config: ToolData, workspaceID: String) {
        widgets = WorkspaceWidget.list(config, workspaceID: workspaceID)
        updateRail()
    }

    private func updateRail() {
        rail?.removeFromSuperview()
        rail = nil
        if widgetsVisible && !hideSidebar {
            let controls = NSHostingView(rootView: WidgetRail(widgets: widgets) { [weak self] in self?.action?($0, $1) })
            if #available(macOS 13, *) { controls.sizingOptions = [] }
            controls.setAccessibilityLabel("Widgets")
            addSubview(controls, positioned: .below, relativeTo: nil)
            rail = controls
        }
        needsLayout = true
    }

    private func showTools() {
        var rows = WorkspaceChoice.tools
        if !hideSidebar {
            rows.append(.init(group: "Widgets", title: widgetsVisible ? "Hide Widgets Bar" : "Show Widgets Bar", symbol: "sidebar.right",
                              command: "toggle-widgets"))
        }
        rows += widgets.filter { !$0.isStandardAction }.map {
            WorkspaceChoice(group: "Widgets", title: $0.name, symbol: $0.symbol, command: "widget", value: $0.id)
        }
        browse("Tools", rows)
    }

    func showTabs() {
        var rows = buttons.map {
            WorkspaceChoice(group: "Tabs", title: $0.name, symbol: $0.symbol, command: "tab", value: $0.id, current: selected == $0.id)
        }
        rows.append(.init(group: "Current Tab", title: "Rename Tab", symbol: "pencil", command: "rename-tab"))
        browse("All Tabs", rows, create: "new-tab", prompt: "Find a tab")
    }

    func updateTabs(ids: [String], titles: [String], selected: String, symbols: [String] = []) {
        if buttons.map(\.id) != ids {
            for button in buttons { button.removeFromSuperview() }
            buttons = ids.map { id in
                let button = TabButton(id)
                button.invoke = { [weak self] in self?.action?("tab", id) }
                button.rename = { [weak self] in self?.action?("rename-tab", id) }
                button.close.invoke = { [weak self] in self?.action?("close-tab", id) }
                button.move = { [weak self] target in self?.reorder?(id, target) }
                document.addSubview(button)
                return button
            }
            reveal = true
        }
        for (i, button) in buttons.enumerated() {
            button.update(titles[i], symbol: symbols.indices.contains(i) ? symbols[i] : "terminal", active: button.id == selected)
        }
        if self.selected != selected { reveal = true }
        self.selected = selected
        if reveal { needsLayout = true }
    }

    func show(_ tab: WorkspaceTab) {
        if shown !== tab.view || shown?.superview !== self {
            if let terminal = window?.firstResponder as? TerminalView, terminal.hasMarkedText() {
                terminal.inputContext?.discardMarkedText()
                terminal.unmarkText()
            }
            if shown?.superview === self { shown?.removeFromSuperview() }
            shown = tab.view
            if let shown { addSubview(shown, positioned: .below, relativeTo: nil) }
        }
        needsLayout = true
        (shown as? PaneSplit)?.setGap(gap)
        layoutSubtreeIfNeeded()
        for pane in tab.panes.values where pane.window === window { pane.terminal?.resumeDisplay() }
        if let window, !ToolPanels.shared.isPresented(in: window) { tab.focusedPane?.focus() }
    }

}

private final class WorkspaceButton: ChromeButton {
    var name = "Workspace"
    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            Chrome.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        Chrome.symbol(symbol, Chrome.accent, x: 15, y: bounds.midY, size: 14)
        Chrome.label(name, Chrome.text, x: 29, y: bounds.midY, width: bounds.width - 51, weight: .semibold)
        Chrome.symbol("chevron.down", Chrome.secondary, x: bounds.maxX - 13, y: bounds.midY, size: 9)
    }
}

private final class TabDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class TabButton: ChromeButton {
    let id: String
    let close = ChromeButton("xmark", "Close Tab")
    var rename: (() -> Void)?
    var move: ((String) -> Void)?
    private(set) var name = ""
    private var active = false
    private weak var destination: TabButton?
    private var dropTarget = false { didSet { needsDisplay = true } }

    init(_ id: String) {
        self.id = id
        super.init("terminal", "Tab")
        close.symbolSize = 9
        addSubview(close)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ name: String, symbol: String, active: Bool) {
        guard self.name != name || self.symbol != symbol || self.active != active else { return }
        self.name = name
        self.symbol = symbol
        self.active = active
        describe(name)
        toolTip = name + (active ? "\nDouble-click to rename · Drag to reorder" : "\nDrag to reorder")
        close.describe("Close Tab · " + name)
        setAccessibilitySelected(active)
        close.isHidden = !active
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        close.frame = NSRect(x: bounds.maxX - 25, y: floor(bounds.midY - 10), width: 20, height: 20)
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        if active || hovered || dropTarget {
            (active ? Chrome.raised : Chrome.hover.withAlphaComponent(0.6)).setFill()
            path.fill()
            (dropTarget ? Chrome.accent : Chrome.line).setStroke()
            path.stroke()
        }
        Chrome.symbol(symbol, active ? Chrome.accent : Chrome.secondary, x: 16, y: bounds.midY, size: 11.5)
        Chrome.label(name, active || hovered ? Chrome.text : Chrome.secondary, x: 30, y: bounds.midY,
                     width: bounds.width - (active ? 57 : 38), weight: active ? .semibold : .medium)
    }

    override func mouseDown(with event: NSEvent) { }
    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        destination?.dropTarget = false
        destination = superview?.subviews.compactMap { $0 as? TabButton }.first {
            $0 !== self && $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
        }
        destination?.dropTarget = true
    }
    override func mouseUp(with event: NSEvent) {
        if let target = destination {
            destination = nil
            target.dropTarget = false
            if target.bounds.contains(target.convert(event.locationInWindow, from: nil)) { move?(target.id) }
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            if active && event.clickCount == 2 { rename?() }
            else if !active { invoke?() }
        }
    }
}
