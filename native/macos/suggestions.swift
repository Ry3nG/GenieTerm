// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import JavaScriptCore

// Only bundled, first-party code runs here. The request and static completion specs
// cross the boundary as data. This uses the same classifier and quoting logic as desktop.
@MainActor
final class CommandRuntime {
    static let shared = CommandRuntime()
    private let commands: JSValue?

    private init() {
        let override = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_APP_PATH"]
        let dir = override.map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
        guard let context = JSContext(),
              let script = try? String(contentsOf: dir.appendingPathComponent("commands.js"), encoding: .utf8),
              let data = try? Data(contentsOf: dir.appendingPathComponent("fig-data"), options: .mappedIfSafe),
              let index = try? JSONDecoder().decode([String: [Int]].self,
                from: Data(contentsOf: dir.appendingPathComponent("fig-index.json"))) else {
            commands = nil
            return
        }
        let hasSpec: @convention(block) (String) -> Bool = { index[$0] != nil }
        let load: @convention(block) (String) -> String = { name in
            guard let span = index[name], span.count == 2, span[0] >= 0, span[1] >= 0,
                  span[0] <= data.count - span[1] else { return "null" }
            return String(decoding: data[span[0]..<(span[0]+span[1])], as: UTF8.self)
        }
        context.setObject(hasSpec, forKeyedSubscript: "hasSpec" as NSString)
        context.setObject(load, forKeyedSubscript: "loadSpecJSON" as NSString)
        context.evaluateScript(script)
        commands = context.exception == nil ? context.objectForKeyedSubscript("GenieCommands") : nil
    }

    func classify(_ command: String) -> (level: String, reasons: [String]) {
        guard let risk = commands?.invokeMethod("classifyCommandRisk", withArguments: [command])?.toDictionary(),
              let level = risk["level"] as? String else { return ("danger", ["Command classification unavailable"]) }
        if commands?.invokeMethod("commandHasHiddenCharacters", withArguments: [command])?.toBool() == true {
            return ("danger", ["Contains invisible characters"])
        }
        return (level, risk["reasons"] as? [String] ?? [])
    }

    func isNaturalLanguage(_ text: String) -> Bool {
        commands?.invokeMethod("isLikelyNaturalLanguageCommand", withArguments: [text])?.toBool() == true
    }

    func suggest(client: WaveClient, input: ShellInput, context: [String: Any],
                 completion: @escaping ([[String: Any]]) -> Void) {
        guard let commands else { completion([]); return }
        let call: @convention(block) (String, JSValue, JSValue) -> Void = { method, value, callback in
            let data = value.toDictionary() as? [String: Any] ?? [:]
            Task { @MainActor in
                do {
                    if method == "fileliststream" {
                        var files = [[String: Any]]()
                        for try await chunk in client.stream(method, data, timeoutMS: 2200) {
                            files += (chunk as? [String: Any])?["fileinfo"] as? [[String: Any]] ?? []
                        }
                        callback.call(withArguments: [files])
                    } else if method == "runcompletiongen" {
                        callback.call(withArguments: [try await client.rpc(method, data, timeoutMS: 2200)])
                    } else { callback.call(withArguments: [NSNull()]) }
                } catch { callback.call(withArguments: [NSNull()]) }
            }
        }
        let done: @convention(block) (JSValue) -> Void = { completion($0.toArray() as? [[String: Any]] ?? []) }
        let offset = String(input.text.unicodeScalars.prefix(input.cursor)).utf16.count
        let fields: [String: Any] = ["text": input.text, "cursorIndex": offset]
        commands.invokeMethod("suggest", withArguments: [fields, context, call, done])
    }
}

@MainActor
private final class CompletionTable: NSTableView {
    // The prompt stays first responder even when choosing with the mouse.
    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) {
        let index = row(at:convert(event.locationInWindow, from:nil))
        guard index >= 0 else { return }
        selectRowIndexes(IndexSet(integer:index), byExtendingSelection:false)
        sendAction(action, to:target)
    }
}

@MainActor
final class PromptSuggestions: NSObject, NSTableViewDataSource {
    private weak var terminal: TerminalView?
    private let client: WaveClient
    private let connection: String
    private let blockID: String
    private var work: Task<Void, Never>?
    private var generation = 0
    private var items = [[String: Any]]()
    private var overlay: NSScrollView?
    private var table: NSTableView?
    private var confirming: Int?
    var enabled = true
    var inlineEnabled = false
    private var submitted: String?
    private var inlineID: String?

    init(client: WaveClient, terminal: TerminalView, block: ToolData) {
        self.client = client
        self.terminal = terminal
        self.connection = blockConnection(block)
        self.blockID = block["oid"] as? String ?? ""
    }

    func dismiss() {
        work?.cancel()
        work = nil
        if let id = inlineID {
            inlineID = nil
            Task { _ = try? await client.rpc("commandaicancel", id) }
        }
        generation += 1
        overlay?.removeFromSuperview()
        confirming = nil
        items.removeAll()
    }

    func submittedInput(_ text: String) {
        submitted = inlineEnabled && text == "\r" ? terminal?.promptInput?.text : nil
        if inlineID != nil { dismiss() }
    }

    // Require a locally submitted prompt as well as a live shell failure.
    // Replaying an old terminal file must never trigger a provider request.
    func offerInline(_ screen: Screen) {
        guard screen.atprompt, let text = submitted, let last = screen.latest,
              last.text == text, !last.running else { return }
        submitted = nil
        guard enabled, inlineEnabled, last.exitcode == 127, !text.hasPrefix(" "),
              let terminal, terminal.window?.firstResponder === terminal,
              CommandRuntime.shared.isNaturalLanguage(text) else { return }
        dismiss()
        let token = generation
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.client.rpc("commandaistatus", ["refresh": false]) as? ToolData
                guard self.generation == token, status?["ready"] as? Bool == true,
                      let engine = status?["engine"] as? String, !engine.isEmpty else { return }
                let id = UUID().uuidString
                self.inlineID = id
                defer { if self.inlineID == id { self.inlineID = nil } }
                let request: ToolData = ["requestid":id, "blockid":self.blockID, "task":"compose", "prompt":text,
                    "context":["connection":self.connection, "shell":screen.shell, "cwd":terminal.cwd]]
                let result = try await self.client.rpc("commandairun", request) as? ToolData
                guard self.generation == token, terminal.window?.firstResponder === terminal,
                      terminal.window?.isKeyWindow == true, terminal.promptInput?.text == "",
                      terminal.screen?.latest?.streamid == last.streamid else { return }
                let proposals = (result?["proposals"] as? [ToolData] ?? []).compactMap { row -> ToolData? in
                    guard let command = row["command"] as? String, !command.isEmpty else { return nil }
                    return ["label":command, "ai":true, "detail":"AI · Insert"]
                }
                self.show(proposals, manual: false)
            } catch { return }
        }
    }

    func request(manual: Bool) {
        dismiss()
        guard manual || enabled, let terminal, let screen = terminal.screen, screen.atprompt, screen.exit == nil,
              let input = terminal.promptInput, !terminal.hasMarkedText(),
              terminal.window?.firstResponder === terminal, !input.text.hasPrefix(" "),
              manual || !input.text.isEmpty else { return }
        let token = generation
        work = Task { [weak self] in
            if !manual { try? await Task.sleep(nanoseconds: 180_000_000) }
            guard let self, !Task.isCancelled else { return }
            let environment: [String: Any] = [
                "connId": self.connection, "shell": screen.shell, "cwd": terminal.cwd,
                "requestKind": manual ? "manual" : "auto",
                "recentCommands": NativeHistory.shared.recent(connection: self.connection)
            ]
            CommandRuntime.shared.suggest(client: self.client, input: input, context: environment) { [weak self] items in
                guard let self, token == self.generation, terminal.promptInput == input,
                      terminal.window?.firstResponder === terminal, terminal.window?.isKeyWindow == true else { return }
                self.show(items, manual: manual)
            }
        }
    }

    private func show(_ matches: [[String: Any]], manual: Bool) {
        guard !matches.isEmpty, let terminal, terminal.window != nil, let screen = terminal.screen,
              screen.offset == 0, !screen.altscreen else { return }
        let caret = terminal.cellRect(col: screen.cursor.col, row: screen.cursor.row)
        guard let frame = Self.frame(in: terminal.bounds, caret: caret, count: matches.count,
                                     topInset: terminal.contentTop) else { return }
        if overlay == nil {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = 7
            scroll.layer?.masksToBounds = true
            scroll.layer?.borderWidth = 1
            let grid = CompletionTable()
            grid.headerView = nil
            grid.rowHeight = 23
            grid.style = .plain
            grid.backgroundColor = Chrome.raised
            grid.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command")))
            grid.dataSource = self
            grid.action = #selector(choose)
            grid.target = self
            scroll.documentView = grid
            overlay = scroll
            table = grid
        }
        guard let overlay, let table else { return }
        items = matches
        terminal.effectiveAppearance.performAsCurrentDrawingAppearance {
            overlay.layer?.borderColor = Chrome.line.cgColor
        }
        overlay.frame = frame
        terminal.addSubview(overlay)
        table.tableColumns[0].width = frame.width - 18
        table.reloadData()
        table.deselectAll(nil)
        if manual { table.selectRowIndexes([0], byExtendingSelection: false) }
        table.scrollRowToVisible(0)
    }

    static func frame(in rect: NSRect, caret: NSRect, count: Int, topInset: CGFloat = 0) -> NSRect? {
        let usable = NSRect(x: rect.minX, y: rect.minY + topInset,
                            width: rect.width, height: max(0, rect.height - topInset))
        let bounds = usable.insetBy(dx: 4, dy: 4)
        let above = caret.minY - bounds.minY, below = bounds.maxY - caret.maxY
        let wanted = CGFloat(min(count, 8) * 26)
        let height = min(wanted, max(above, below))
        let width = min(470, bounds.width)
        guard height >= 25, width >= 100, bounds.intersects(caret) else { return nil }
        let x = min(max(caret.minX, bounds.minX), bounds.maxX - width)
        let y = below >= height ? caret.maxY : caret.minY - height
        return NSRect(x: x, y: y, width: width, height: height)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? {
        guard items.indices.contains(row) else { return nil }
        if row == confirming { return "Confirm insert?  " + (items[row]["label"] as? String ?? "") }
        return [items[row]["label"], items[row]["detail"]].compactMap { $0 as? String }.joined(separator: "    ")
    }

    func consume(_ event: NSEvent) -> Bool {
        guard !items.isEmpty, let table else {
            if event.keyCode == 53 && work != nil { dismiss() }
            return false
        }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            dismiss()
            return false
        }
        switch event.keyCode {
        case 53: dismiss(); return true
        case 126, 125:
            if confirming != nil { confirming = nil; table.reloadData() }
            let step = event.keyCode == 125 ? 1 : -1
            let current = table.selectedRow
            let index = current < 0 ? (step > 0 ? 0 : items.count - 1) : (current + step + items.count) % items.count
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            return true
        case 36, 48:
            if table.selectedRow >= 0 { choose(); return true }
        default: break
        }
        dismiss()
        return false
    }

    @objc private func choose() {
        guard let row = table?.selectedRow, items.indices.contains(row), let terminal,
              terminal.screen?.atprompt == true else { return }
        let item = items[row]
        let ai = item["ai"] as? Bool == true
        let label = item["label"] as? String ?? ""
        let dangerous = ai ? CommandRuntime.shared.classify(label).level == "danger" : item["dangerous"] as? Bool == true
        if dangerous && confirming != row {
            confirming = row
            table?.reloadData()
            table?.selectRowIndexes(IndexSet(integer:row), byExtendingSelection:false)
            return
        }
        dismiss()
        if ai {
            _ = terminal.insertCommand(label)
            return
        }
        guard let sequence = item["sequence"] as? String else { return }
        // The completion helper emits cursor-right and backspace. Filenames can contain newlines.
        let plain = sequence.replacingOccurrences(of: "\u{1b}[C", with: "").replacingOccurrences(of: "\u{7f}", with: "")
        guard !plain.unicodeScalars.contains(where: { $0.value < 32 }) else { return }
        terminal.send(sequence)
    }
}

extension TerminalView {
    var promptInput: ShellInput? {
        guard let screen, screen.atprompt else { return nil }
        return screen.shell == "zsh" ? screen.input : mirrored
    }

    // Shells without OSC 16162 I only expose prompt boundaries. Stop guessing
    // once history navigation or a custom editor binding changes the buffer.
    func trackPromptInput(_ raw: String) {
        guard let screen, screen.atprompt, screen.shell != "zsh", !screen.altscreen else { return }
        let replace = "\u{1b}[24;8~"
        var input = raw
        if input.hasPrefix(replace) {
            mirrored = ShellInput(text: "", cursor: 0)
            input = String(input.dropFirst(replace.count))
        }
        guard let current = mirrored else { return }
        var chars = Array(current.text.unicodeScalars)
        var pos = current.cursor
        switch input {
        case "\u{1b}[I", "\u{1b}[O": return
        case "\u{1b}[D", "\u{2}": pos = max(0, pos - 1)
        case "\u{1b}[C", "\u{6}": pos = min(chars.count, pos + 1)
        case "\u{1b}[H", "\u{1}": pos = 0
        case "\u{1b}[F", "\u{5}": pos = chars.count
        case "\u{15}": chars.removeFirst(pos); pos = 0
        case "\u{b}": chars.removeLast(chars.count - pos)
        case "\u{1b}[3~": if pos < chars.count { chars.remove(at: pos) }
        default:
            if input.hasPrefix("\u{1b}[200~"), input.hasSuffix("\u{1b}[201~") {
                input = String(input.dropFirst(6).dropLast(6))
            }
            for scalar in input.unicodeScalars {
                if scalar.value == 127 {
                    if pos > 0 { pos -= 1; chars.remove(at: pos) }
                } else if scalar.value >= 32 && chars.count < 4096 {
                    chars.insert(scalar, at: pos); pos += 1
                } else {
                    mirrored = nil
                    suggestions?.dismiss()
                    return
                }
            }
        }
        mirrored = ShellInput(text: String(String.UnicodeScalarView(chars)), cursor: pos)
        suggestions?.request(manual: false)
    }

    var cwd: String {
        guard let value = screen?.directory, !value.isEmpty else { return "~" }
        return URL(string: value)?.path ?? "~"
    }

    func configureInput(client: WaveClient, block: [String: Any]) {
        suggestions = PromptSuggestions(client: client, terminal: self, block: block)
    }

    func didUpdateInput(old: Screen?, next: Screen) {
        if next.prompts != old?.prompts || old?.atprompt != next.atprompt {
            mirrored = next.atprompt ? next.input : nil
        }
        if old?.mousemotion != next.mousemotion { updateTrackingAreas() }
        if old?.input != next.input || old?.atprompt != next.atprompt {
            suggestions?.request(manual: false)
        }
        if next.prompts != old?.prompts { suggestions?.offerInline(next) }
    }

    @discardableResult
    func insertCommand(_ text: String, run: Bool = false) -> Bool {
        guard let screen, screen.atprompt, screen.exit == nil, !hasMarkedText(), !text.isEmpty,
              screen.replace || promptInput?.text == "",
              !text.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 }),
              !text.contains("\u{9b}"), screen.bracketedpaste || !text.contains("\n") else { return false }
        let value = screen.bracketedpaste ? "\u{1b}[200~" + text + "\u{1b}[201~" : text
        send((screen.replace ? "\u{1b}[24;8~" : "") + value + (run ? "\r" : ""))
        return true
    }
}
