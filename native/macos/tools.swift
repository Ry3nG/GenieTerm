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
        let value = raw.hasPrefix("localhost:") || raw.hasPrefix("127.0.0.1:") ? "http://" + raw : raw
        if let url = URLComponents(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
           let address = url.host, url.user == nil {
            let local = ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(address.lowercased())
            if local && !host.isEmpty && forward {
                let port = url.port ?? (url.scheme == "https" ? 443 : 80)
                guard (1...65535).contains(port), confirmAction("Forward port \(port) from \(host)?", value) else { return }
                Task {
                    do {
                        let tunnel = try await client.rpc("portforwardstart", ["connname":host, "remoteport":port]) as? ToolData
                        guard let localPort = tunnel?["localport"] as? Int else { throw WaveError("Forward is unavailable.") }
                        var target = url
                        target.host = "127.0.0.1"
                        target.port = localPort
                        if let address = target.string { open(["view":"web", "url":address]) }
                    } catch { NSAlert(error:error).runModal() }
                }
            } else { open(["view":"web", "url":value]) }
            return
        }
        var path = raw
        if raw.hasPrefix("file://"), let url = URL(string: raw) { path = url.path }
        else if raw.contains("://") || !raw.contains("/") { return }
        if !path.hasPrefix("/") && !path.hasPrefix("~/") { path = (cwd as NSString).appendingPathComponent(path) }
        open(["view":"preview", "file":path, "connection":host])
    }
}

@MainActor
final class ToolPanels: NSObject, NSWindowDelegate {
    static let shared = ToolPanels()
    private var panels = [ObjectIdentifier: NSWindow]()

    func show<Content: View>(_ title: String, size: NSSize = NSSize(width: 630, height: 440),
                             _ content: (@escaping () -> Void) -> Content) {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = title
        panel.contentMinSize = NSSize(width: min(450, size.width), height: min(320, size.height))
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.appearance = NSApp.keyWindow?.appearance
        panel.delegate = self
        let close: () -> Void = { [weak panel] in panel?.close() }
        panel.contentView = NSHostingView(rootView: content(close).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            .onExitCommand(perform: close))
        panels[ObjectIdentifier(panel)] = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { panels.removeValue(forKey: ObjectIdentifier(window)) }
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
        return NSHostingView(rootView: HostPane(ctx: ctx).padding(10))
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
    switch action {
    case "ssh": panels.show("SSH Connections") { Connections(ctx: ctx, close: $0) }
    case "sessions": panels.show("Durable Sessions") { Sessions(ctx: ctx, close: $0, all: true) }
    case "settings": panels.show("Settings", size: NSSize(width: 610, height: 555)) { _ in NativeSettings(ctx: ctx) }
    case "history": panels.show("Command History") { HistoryPanel(ctx: ctx, close: $0) }
    case "ai", "explain", "fix": panels.show("Command AI", size: NSSize(width: 688, height: 600)) {
        AIComposer(ctx: ctx, close: $0, mode: action == "ai" ? "compose" : action)
    }
    case "completion": terminal?.suggestions?.request(manual: true)
    case "search", "inspector":
        guard let terminal else { return }
        panels.show(action == "inspector" ? "Command Output" : "Find in Terminal") {
            OutputPanel(ctx: ctx, terminal: terminal, inspect: action == "inspector", close: $0)
        }
    case "palette", "help":
        panels.show(action == "help" ? "Quick Start" : "Command Palette") { ToolPalette(ctx: ctx, close: $0, help: action == "help") }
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
        ("output", "Command Output", "Run a command first. Click its marker beside the prompt to search and copy the output independently of the live terminal."),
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
                    switch id {
                    case "output": ctx.open(["action": "inspector"])
                    case "host": ctx.open(["view": "host", "connection": ctx.host, "host:tab": "ports"])
                    case "files": ctx.openView("preview")
                    default: ctx.open(["action": id])
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Spacer()
            HStack {
                Button("Back") { move(to: index - 1) }.disabled(index == 0)
                Spacer()
                Button(index + 1 == Self.topics.count ? "Finish" : "Next") { move(to: index + 1) }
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
    @State private var query = ""
    @State private var selected = 0

    private var matches: [NSMenuItem] {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        return items.filter { item in
            let action = item.representedObject as? String ?? ""
            if action.isEmpty {
                guard let selector = item.action, ["saveDocument:", "cut:", "copy:", "paste:", "undo:", "redo:",
                       "selectAll:", "performMiniaturize:", "performClose:"].contains(NSStringFromSelector(selector)) else { return false }
            }
            if action == (help ? "help" : "palette") { return false }
            return query.isEmpty || item.title.localizedCaseInsensitiveContains(query) ||
                action.localizedCaseInsensitiveContains(query) || shortcut(item).localizedCaseInsensitiveContains(query)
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

    private func perform(_ item: NSMenuItem) {
        close()
        if let action = item.representedObject as? String {
            ctx.open(["action": action, "value": String(item.tag)])
        } else if let selector = item.action {
            NSApp.sendAction(selector, to: item.target, from: item)
        }
    }

    var body: some View {
        let rows = matches
        VStack(alignment: .leading, spacing: 8) {
            if help {
                Text("Run a command in the terminal. Open a tab with ⌘T or split the current block with ⌘D. Drag a block header to change the layout.")
                Button("Feature Tour") { close(); ctx.open(["action": "tour"]) }
            }
            PaletteSearch(query: $query, navigate: { delta in
                if !rows.isEmpty { selected = (selected + delta + rows.count) % rows.count }
            }, run: {
                if rows.indices.contains(selected) { perform(rows[selected]) }
            }, close: close)
            .frame(height: 26)
            .onChange(of: query) { _ in selected = 0 }
            if rows.isEmpty { Text("No matching actions").foregroundStyle(.secondary) }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(rows.indices, id: \.self) { i in
                            Button { perform(rows[i]) } label: {
                                HStack {
                                    Text(rows[i].title)
                                    Spacer()
                                    Text(shortcut(rows[i])).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(i == selected ? Color.accentColor.opacity(0.24) : Color.clear)
                                .cornerRadius(5).contentShape(Rectangle())
                            }.buttonStyle(.plain).id(i)
                        }
                    }
                }
                .onChange(of: selected) { reader.scrollTo($0) }
                .onChange(of: query) { _ in reader.scrollTo(0) }
            }
            Text("↑ ↓ to choose    ↩ to run    Esc to close").font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct PaletteSearch: NSViewRepresentable {
    @Binding var query: String
    var navigate: (Int) -> Void
    var run: () -> Void
    var close: () -> Void

    func makeCoordinator() -> Delegate { Delegate(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Find an action or shortcut"
        field.delegate = context.coordinator
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) { context.coordinator.search = self }

    @MainActor
    final class Delegate: NSObject, NSSearchFieldDelegate {
        var search: PaletteSearch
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
            case "cancelOperation:": search.close()
            default: return false
            }
            return true
        }
    }
}
