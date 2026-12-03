// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

typealias ToolData = [String: Any]

func blockConnection(_ block: ToolData) -> String {
    let name = (block["meta"] as? ToolData)?["connection"] as? String ?? ""
    return name == "local" ? "" : name
}

@MainActor
func confirmAction(_ title: String, _ message: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Continue")
    return alert.runModal() == .alertSecondButtonReturn
}

@MainActor
func copyToolText(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

@MainActor
struct ToolContext {
    let client: WaveClient
    let terminal: TerminalView?
    let block: ToolData
    let open: (ToolData) -> Void

    // Resolve the owning block even when it is a Files/Host pane, or a
    // terminal temporarily replaced by an inline app. The key window may
    // have changed while a request was in flight.
    var anchor: NSView? {
        if let terminal, terminal.window != nil { return terminal }
        guard !blockID.isEmpty else { return terminal }
        for case let window as WorkspaceWindow in NSApp.windows {
            if let pane = window.active?.panes[blockID], pane.window === window,
               terminal == nil || pane.terminal === terminal {
                return pane
            }
        }
        return terminal
    }
    var meta: ToolData { block["meta"] as? ToolData ?? [:] }
    var blockID: String { block["oid"] as? String ?? "" }
    var host: String { blockConnection(block) }
    var cwd: String { terminal?.cwd ?? meta["cmd:cwd"] as? String ?? "~" }

    func openView(_ view: String) {
        var attributes: ToolData = ["view": view, "connection": host]
        if view == "term" { attributes["controller"] = "shell"; attributes["cmd:cwd"] = cwd }
        if view == "preview" { attributes["file"] = cwd }
        open(attributes)
    }

    func show(_ action: String) {
        showTool(action, client: client, terminal: terminal, block: block, open: open)
    }

    func openTarget(_ raw: String, forward: Bool) {
        guard !raw.isEmpty, raw.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        let lower = raw.lowercased()
        let value = (lower.hasPrefix("localhost:") || lower.hasPrefix("127.0.0.1:")
                     || lower.hasPrefix("0.0.0.0:") || lower.hasPrefix("[::1]:")) ? "http://" + raw : raw
        if let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
           ["https", "http"].contains(scheme), let address = url.host, url.user == nil {
            let local = ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(address.lowercased())
            if local && !host.isEmpty && forward {
                let port = url.port ?? (scheme == "https" ? 443 : 80)
                guard (1...65535).contains(port), confirmAction("Forward port \(port) from \(host)?", value) else { return }
                let remoteHost = (address == "[::1]" || address == "::1") ? "::1" : "127.0.0.1"
                Task {
                    do {
                        let tunnel = try await client.rpc("portforwardstart", ["connname": host, "remotehost": remoteHost, "remoteport": port]) as? ToolData
                        guard let localPort = tunnel?["localport"] as? Int else { throw WaveError("Forward is unavailable.") }
                        var target = url
                        target.host = "127.0.0.1"
                        target.port = localPort
                        if let address = target.string { open(["view": "web", "url": address]) }
                    } catch { NSAlert(error: error).runModal() }
                }
            } else { open(["view": "web", "url": value]) }
            return
        }
        var path = raw
        if lower.hasPrefix("file://"), let url = URL(string: raw) { path = url.path }
        else if raw.contains("://") || (!raw.contains("/") && !TerminalView.isLinkToken(raw)) { return }
        var attributes: ToolData = ["view": "preview", "connection": host]
        if let match = FileText.positionSuffix(in: path) {
            attributes["file:position"] = String(path[match].dropFirst())
            path.removeSubrange(match)
        }
        if !path.hasPrefix("/") && !path.hasPrefix("~/") { path = (cwd as NSString).appendingPathComponent(path) }
        attributes["file"] = path
        open(attributes)
    }
}

@MainActor
func installTools(client: WaveClient) {
    NativeHistory.shared.load(client.dataDirectory)
    _ = client.observe("userinput") { [weak client] event in
        guard let client, let request = event["data"] as? ToolData, let id = request["requestid"] as? String else { return }
        let alert = NSAlert()
        alert.messageText = request["title"] as? String ?? "Connection request"
        alert.informativeText = request["querytext"] as? String ?? ""
        let field: NSTextField = (request["publictext"] as? Bool == true) ? NSTextField() : NSSecureTextField()
        if request["responsetype"] as? String == "text" {
            field.frame = NSRect(x: 0, y: 0, width: 360, height: 26)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        if let label = request["checkboxmsg"] as? String, !label.isEmpty {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = label
        }
        alert.addButton(withTitle: request["oklabel"] as? String ?? "OK")
        alert.addButton(withTitle: request["cancellabel"] as? String ?? "Cancel")
        let reply: (NSApplication.ModalResponse) -> Void = { code in
            let ok = code == .alertFirstButtonReturn
            var fields: ToolData = ["type": "userinputresp", "requestid": id, "confirm": ok,
                                    "checkboxstat": alert.suppressionButton?.state == .on]
            if ok { fields["text"] = field.stringValue }
            else { fields["errormsg"] = "Cancelled" }
            Task { _ = try? await client.service("userinput", "SendUserInputResponse", [fields]) }
        }
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: parent, completionHandler: reply)
            let timeout = (request["timeoutms"] as? Double ?? 60000) / 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, timeout)) { [weak parent, weak alert] in
                if let parent, let window = alert?.window, window.sheetParent === parent {
                    parent.endSheet(window, returnCode: .cancel)
                }
            }
        } else { reply(alert.runModal()) }
    }
}

@MainActor
func makeToolView(client: WaveClient, block: ToolData, open: @escaping (ToolData) -> Void) -> NSView {
    let ctx = ToolContext(client: client, terminal: nil, block: block, open: open)
    switch ctx.meta["view"] as? String {
    case "host", "processviewer", "sysinfo":
        return NSHostingView(rootView: HostPane(ctx: ctx))
    case "waveconfig":
        return NSHostingView(rootView: NativeSettings(ctx: ctx).padding())
    case "vdom":
        return NativeVDomView(client: client, block: block, open: open)
    case "preview", "codeeditor", "web", "webview":
        return makeFileView(client: client, block: block, open: open)
    default:
        return NSTextField(wrappingLabelWithString: "Unsupported block type: " + (ctx.meta["view"] as? String ?? "unknown"))
    }
}

@MainActor
func showTool(_ action: String, client: WaveClient, terminal: TerminalView?, block: ToolData,
              open: @escaping (ToolData) -> Void) {
    let ctx = ToolContext(client: client, terminal: terminal, block: block, open: open)
    let panels = ToolPanels.shared
    let anchor = ctx.anchor
    guard anchor?.window != nil else { return }
    switch action {
    case "ssh": panels.show("SSH Connections", size: NSSize(width: 536, height: 520), in: anchor) { Connections(ctx: ctx, close: $0) }
    case "sessions": panels.show("Durable Sessions", in: anchor) { Sessions(ctx: ctx, close: $0, all: true) }
    case "settings": panels.show("Settings", size: NSSize(width: 790, height: 610), in: anchor) { NativeSettings(ctx: ctx, close: $0) }
    case "history": panels.show("Command History", in: anchor) { HistoryPanel(ctx: ctx, close: $0) }
    case "ai", "explain", "fix": showCommandAI(ctx: ctx, mode: action == "ai" ? "compose" : action)
    case "completion": terminal?.suggestions?.request(manual: true)
    case "search":
        guard let terminal else { return }
        panels.show("Find in Terminal", size:NSSize(width:380,height:92), in:terminal) {
            TerminalFind(terminal:terminal,close:$0)
        }
    case "inspector":
        if let terminal { showInspector(ctx:ctx,terminal:terminal) }
    case "palette", "help":
        panels.show(action == "help" ? "Quick Start" : "Command Palette", in: anchor) { ToolPalette(ctx: ctx, close: $0, help: action == "help") }
    default: open(["action": action])
    }
}

@MainActor
struct FeatureTour: View {
    let ctx: ToolContext
    let close: () -> Void
    private let clientID: String
    private static let version = "v1.6.0"
    private static let topics = [
        ("history", "Command History", "Search past commands by text. Select a result to revisit its output or reuse the command at the prompt."),
        ("output", "Command Output", "Run a command first. Double-click its status marker to search or copy that command’s output. Escape returns you to the prompt."),
        ("host", "Listening Ports", "View the ports on this host. On SSH, forward a service to your Mac and open it in the browser."),
        ("files", "Files", "Browse the shell’s current directory. Open a file to preview or edit it, or transfer it between hosts.")
    ]
    @State private var index: Int
    @State private var saving = false
    @State private var error = ""

    init(ctx: ToolContext, state: ToolData, close: @escaping () -> Void) {
        self.ctx = ctx
        self.close = close
        clientID = state["oid"] as? String ?? ""
        let meta = state["meta"] as? ToolData ?? [:]
        let resume = meta["onboarding:featureversion"] as? String == Self.version &&
            meta["onboarding:featuretour"] as? String != "done"
        let saved = Self.topics.firstIndex { $0.0 == meta["onboarding:featurestep"] as? String } ?? 0
        _index = State(initialValue: resume ? saved : 0)
    }

    var body: some View {
        let (id, title, detail) = Self.topics[index]
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            Text(detail).fixedSize(horizontal: false, vertical: true)
            if id == "output" && ctx.terminal == nil {
                Text("Open a shell and resume the tour from Help.").foregroundStyle(.secondary)
            } else {
                Button("Open " + title) {
                    Task {
                        let next = index + 1
                        let done = next == Self.topics.count
                        let meta = ["onboarding:featureversion": Self.version, "onboarding:featuretour": done ? "done" : "active",
                                    "onboarding:featurestep": Self.topics[done ? 0 : next].0]
                        _ = try? await ctx.client.service("object", "UpdateObjectMeta", ["client:" + clientID, meta])
                    }
                    switch id {
                    case "output": ctx.open(["action": "inspector"])
                    case "host": ctx.open(["view": "host", "connection": ctx.host, "host:tab": "ports"])
                    case "files": ctx.openView("preview")
                    default: ctx.open(["action": id])
                    }
                }.buttonStyle(.gtSecondary)
            }
            if !error.isEmpty { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
            Spacer()
            HStack {
                Button("Back") { move(to: index - 1) }.buttonStyle(.gtSecondary).disabled(index == 0)
                Spacer()
                Button(index + 1 == Self.topics.count ? "Finish" : "Next") { move(to: index + 1) }
                    .buttonStyle(.gtPrimary)
                    .keyboardShortcut(.defaultAction)
            }.disabled(saving)
        }
    }

    private func move(to next: Int) {
        let done = next == Self.topics.count
        let meta = ["onboarding:featureversion": Self.version, "onboarding:featuretour": done ? "done" : "active",
                    "onboarding:featurestep": Self.topics[done ? 0 : next].0]
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await ctx.client.service("object", "UpdateObjectMeta", ["client:" + clientID, meta])
                error = ""
                if done { close() } else { index = next }
            } catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor
private struct ToolPalette: View {
    let ctx: ToolContext
    let close: () -> Void
    let help: Bool
    private var actions: [NSMenuItem] {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        return items.filter { item in
            let action = item.representedObject as? String ?? ""
            if action.isEmpty {
                guard let selector = item.action else { return false }
                let name = NSStringFromSelector(selector)
                if name == "saveDocument:" {
                    guard ["preview", "codeeditor"].contains(ctx.meta["view"] as? String ?? "") else { return false }
                } else if !["cut:", "copy:", "paste:", "undo:", "redo:",
                            "selectAll:", "performMiniaturize:", "performClose:"].contains(name) {
                    return false
                }
            }
            if action == (help ? "help" : "palette") { return false }
            if ctx.terminal == nil, ["completion","inspector","reconnect","explain","fix","previous-command",
                                      "next-command","live-output","font-up","font-down","font-reset"].contains(action) {
                return false
            }
            return true
        }
    }

    private func shortcut(_ item: NSMenuItem) -> String {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return "" }
        let symbols = [" ": "Space", "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→",
                       "{": "[", "}": "]", "?": "/"]
        var flags = item.keyEquivalentModifierMask
        if key.lowercased() != key || ["{", "}", "?"].contains(key) { flags.insert(.shift) }
        var prefix = ""
        if flags.contains(.control) { prefix += "⌃" }
        if flags.contains(.option) { prefix += "⌥" }
        if flags.contains(.shift) { prefix += "⇧" }
        if flags.contains(.command) { prefix += "⌘" }
        return prefix + (symbols[key] ?? key.uppercased())
    }

    private func choice(_ item: NSMenuItem, index: Int) -> WorkspaceChoice {
        let action = item.representedObject as? String ?? ""
        let group = item.menu?.title ?? "GenieTerm"
        let symbol = WorkspaceChoice.tools.first { $0.command == action }?.symbol ??
            ["Terminal":"terminal", "Layout":"rectangle.split.2x1", "File":"doc",
             "Edit":"pencil", "Window":"macwindow", "Help":"questionmark.circle"][group] ?? "command"
        return WorkspaceChoice(group:group, title:item.title, symbol:symbol, command:action,
                               value:String(index), shortcut:shortcut(item))
    }

    private func perform(_ item: NSMenuItem) {
        if let action = item.representedObject as? String {
            if ["settings","history","ssh","sessions","inspector","ai","fix","explain","help","palette"].contains(action)
                || (action == "search" && ctx.terminal != nil) {
                ctx.show(action)
            } else {
                close()
                ctx.open(["action": action, "value": item.tag == 0 ? "" : String(item.tag)])
            }
        } else if let selector = item.action {
            NSApp.sendAction(selector, to: item.target, from: item)
        }
    }

    var body: some View {
        let items = actions
        let rows = items.enumerated().map { choice($0.element, index:$0.offset) }
        VStack(alignment: .leading, spacing: 10) {
            if help {
                Text("Open a tab with ⌘T or split the current block with ⌘D. Drag a block header to rearrange the layout.")
                Button("Feature Tour") { close(); ctx.open(["action": "tour"]) }
            }
            WorkspaceBrowser(entries: rows, placeholder: "Find an action or shortcut", close: close) { _, value in
                if let index = Int(value), items.indices.contains(index) { perform(items[index]) }
            }
        }
    }
}

@MainActor
struct PaletteSearch: NSViewRepresentable {
    @Binding var query: String
    var navigate: (Int) -> Void
    var run: () -> Void
    var close: () -> Void

    var placeholder = "Find an action or shortcut"
    var focusTrigger = 0

    func makeCoordinator() -> Delegate { Delegate(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        context.coordinator.lastFocusTrigger = focusTrigger
        DispatchQueue.main.async {
            if field.isEnabled, !field.isHiddenOrHasHiddenAncestor { field.window?.makeFirstResponder(field) }
        }
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.search = self
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != query, (field.currentEditor() as? NSTextInputClient)?.hasMarkedText() != true {
            field.stringValue = query
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                if field.isEnabled, !field.isHiddenOrHasHiddenAncestor { field.window?.makeFirstResponder(field) }
            }
        }
    }

    @MainActor
    final class Delegate: NSObject, NSSearchFieldDelegate {
        var search: PaletteSearch
        var lastFocusTrigger = 0
        init(_ search: PaletteSearch) { self.search = search }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { search.query = field.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch NSStringFromSelector(command) {
            case "moveUp:": search.navigate(-1)
            case "moveDown:": search.navigate(1)
            case "insertNewline:": search.run()
            case "cancelOperation:":
                if let window = control.window, let surface = ToolPanels.shared.surface(in: window) {
                    surface.cancelOperation(nil)
                } else {
                    search.close()
                }
            default: return false
            }
            return true
        }
    }
}
