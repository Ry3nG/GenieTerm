// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

struct HistoryEntry: Identifiable, Codable {
    let id, blockid, tabid: String
    let commandblockid: Int64
    let command, connection, cwd, shell: String
    let startts, donets: Int64
    let exitcode: Int?
    let status: String
    var streamid: String?

    var failureLabel: String? {
        if let exitcode, exitcode != 0 { return "Exit \(exitcode)" }
        return status == "failed" ? "Failed" : nil
    }
}

@MainActor
final class NativeHistory: ObservableObject {
    static let shared = NativeHistory()
    private struct Library: Codable {
        var version = 2
        var revision = 0
        var history = [HistoryEntry]()
    }
    @Published private var library = Library()
    @Published private(set) var error = ""
    private var file: URL?
    private var pending: DispatchWorkItem?
    var entries: [HistoryEntry] { library.history }

    func load(_ directory: URL) {
        let path = directory.appendingPathComponent("command-history.json")
        guard file != path else { return }
        flush()
        file = nil
        library = Library()
        do {
            if FileManager.default.fileExists(atPath: path.path) {
                let store = try JSONDecoder().decode(Library.self, from: Data(contentsOf: path))
                guard store.version == 2 else { throw WaveError("Unrecognized history format") }
                library = store
            }
            file = path
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    func recent(connection: String) -> [String] {
        entries.lazy.filter { $0.connection == connection }.prefix(100).map(\.command)
    }

    func add(_ entries: [HistoryEntry]) {
        guard !entries.isEmpty else { return }
        var seen = Set<String>()
        library.history = Array((entries + library.history).filter { seen.insert($0.id).inserted }
            .sorted { $0.startts > $1.startts }.prefix(500))
        changed()
    }

    func remove(_ id: String?) {
        if let id { library.history.removeAll { $0.id == id } }
        else { library.history.removeAll() }
        changed()
        flush()
    }

    private func changed() {
        library.revision += 1
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flush() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func flush() {
        guard let pending, let file else { return }
        pending.cancel()
        self.pending = nil
        do {
            try JSONEncoder().encode(library).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            error = ""
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
func saveCommands(_ client: WaveClient, block: ToolData, json: String) {
    guard let commands = try? JSONDecoder().decode([CommandMark].self, from: Data(json.utf8)),
          let id = block["oid"] as? String else { return }
    let meta = block["meta"] as? ToolData ?? [:]
    let tab = (block["parentoref"] as? String)?.split(separator: ":").last.map(String.init) ?? ""
    let history = NativeHistory.shared
    history.load(client.dataDirectory)
    let entries = commands.compactMap { item -> HistoryEntry? in
        guard !item.text.isEmpty, !item.text.hasPrefix(" "), !item.text.hasPrefix("# command too large") else { return nil }
        let cwd = URL(string: item.directory)?.path ?? meta["cmd:cwd"] as? String ?? ""
        let status = item.exitcode.map { $0 == 0 ? "success" : "failed" } ?? "unknown"
        return HistoryEntry(id: "\(id):\(item.started)", blockid: id, tabid: tab, commandblockid: item.started,
                            command: String(item.text.prefix(4096)), connection: blockConnection(block), cwd: cwd,
                            shell: meta["shell"] as? String ?? "", startts: item.started,
                            donets: Int64(Date().timeIntervalSince1970 * 1000), exitcode: item.exitcode, status: status, streamid: item.streamid)
    }
    history.add(entries)
    if let last = entries.last {
        let focused = (NSApp.keyWindow as? WorkspaceWindow)?.active?.focusedPane?.id
        if !NSApp.isActive || focused != id {
            let threshold = WorkspaceManager.preferences.resolve(meta)["term:notifyafter"] as? Double ?? 10
            CommandNotifications.shared.notify(last, threshold: threshold)
        }
    }
}

@MainActor
struct HistoryPanel: View {
    let ctx: ToolContext
    let close: () -> Void
    @ObservedObject private var history = NativeHistory.shared
    @State private var filter = ""
    @State private var status = "all"
    @State private var selected: String?
    @State private var hovered: String?
    @State private var message = ""
    @State private var messageError = false
    @State private var clearing = false
    private var rows: [HistoryEntry] {
        history.entries.filter { entry in
            (status == "all" || status == entry.status) &&
            (filter.isEmpty || [entry.command, entry.cwd, entry.connection].contains { $0.localizedCaseInsensitiveContains(filter) })
        }
    }
    private func open(_ row: HistoryEntry) {
        if row.blockid == ctx.blockID {
            guard let terminal = ctx.terminal, let mark = terminal.retainedCommands().first(where: {
                ($0.streamid == row.streamid || $0.started == row.startts) && String($0.text.prefix(4096)) == row.command
            }) else { message = "The original output is no longer in scrollback."; messageError = true; return }
            terminal.jump(to: mark)
            close()
        } else {
            close()
            ctx.open(["blockid": row.blockid, "startts": row.startts, "command": row.command, "streamid": row.streamid ?? ""])
        }
    }

    private func select(_ delta: Int) {
        let matches = rows
        guard !matches.isEmpty else { return }
        hovered = nil
        let i = matches.firstIndex { $0.id == selected } ?? (delta > 0 ? -1 : matches.count)
        selected = matches[max(0, min(matches.count - 1, i + delta))].id
    }

    private func deleteSelected(_ row: HistoryEntry, from matches: [HistoryEntry]) {
        if let idx = matches.firstIndex(where: { $0.id == row.id }) {
            if idx + 1 < matches.count { selected = matches[idx + 1].id }
            else if idx > 0 { selected = matches[idx - 1].id }
            else { selected = nil }
        }
        history.remove(row.id)
    }

    private func item(_ entry: HistoryEntry, isSelected: Bool) -> some View {
        let host = entry.connection.isEmpty ? "Local" : entry.connection
        let location = [host, entry.cwd].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let status = entry.exitcode.map { "Exit \($0)" } ?? entry.status.capitalized
        let failed = entry.failureLabel != nil
        let success = entry.status == "success"
        let accent = Color(nsColor: Chrome.accent)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: failed ? "xmark.circle.fill" : success ? "checkmark.circle" : "minus.circle")
                .font(.system(size: 12.5))
                .foregroundColor(failed ? .red : success ? .green : Color(nsColor: Chrome.secondary))
                .accessibilityLabel(status).help(status)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.command)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundColor(Color(nsColor: Chrome.text))
                        .lineLimit(2)
                        .help(entry.command)
                    Spacer(minLength: 4)
                    if let failure = entry.failureLabel {
                        Text(failure)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.red.opacity(0.14)))
                            .fixedSize()
                    }
                }
                HStack {
                    Text(location).lineLimit(1).truncationMode(.middle).help(location)
                    Spacer(minLength: 0)
                    if entry.startts > 0 {
                        let date = Date(timeIntervalSince1970: Double(entry.startts) / 1000)
                        Text(date, format: .dateTime.month().day().hour().minute()).fixedSize()
                    }
                }
                .font(.system(size: 11))
                .foregroundColor(Color(nsColor: Chrome.secondary))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isSelected ? accent.opacity(0.15)
                  : (hovered == entry.id ? Color(nsColor: Chrome.hover) : .clear)))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selected = entry.id
            open(entry)
        }
        .onTapGesture(count: 1) {
            selected = entry.id
        }
        .onHover { inside in
            if inside { hovered = entry.id } else if hovered == entry.id { hovered = nil }
        }
    }

    var body: some View {
        let matches = rows
        return VStack(alignment: .leading, spacing: 10) {
            PaletteSearch(query: $filter, navigate: select, run: {
                if let row = matches.first(where: { $0.id == selected }) ?? matches.first { open(row) }
            }, close: close, placeholder: "Search commands, hosts or folders")
                .frame(height: 28)
            GTSegmentedControl(options: [("all", "All"), ("success", "Success"), ("failed", "Failed"), ("unknown", "Unknown")],
                               selection: $status, compact: true)
            if matches.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 24))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                    Text(history.entries.isEmpty ? "No saved commands" : "No matching commands")
                        .font(.system(size: 13.5, weight: .semibold))
                    if history.entries.isEmpty {
                        Text("Commands appear here after you run them in a supported shell.")
                            .font(.system(size: 12))
                            .multilineTextAlignment(.center)
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                    } else {
                        Button("Reset Filters") { filter = ""; status = "all" }
                            .buttonStyle(.gtSecondaryCompact)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(matches) { entry in
                                item(entry, isSelected: selected == entry.id).id(entry.id)
                            }
                        }
                    }
                    .onChange(of: selected) { id in if let id { proxy.scrollTo(id) } }
                }
            }
            if !history.error.isEmpty {
                Label(history.error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundColor(.orange)
            }
            if !message.isEmpty {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundColor(messageError ? .orange : Color(nsColor: Chrome.secondary))
            }
            Color(nsColor: Chrome.subtleLine).frame(height: 1)
            if clearing {
                HStack(spacing: 8) {
                    Text("Clear all saved commands?").font(.system(size: 12))
                    Spacer(minLength: 4)
                    Button("Cancel") { clearing = false }.buttonStyle(.gtSecondaryCompact)
                    Button("Clear All", role: .destructive) { history.remove(nil); selected = nil; clearing = false }
                        .buttonStyle(.gtDestructiveCompact)
                }
            } else {
                HStack(spacing: 6) {
                    Button("Clear…") { clearing = true }
                        .buttonStyle(.gtGhostCompact)
                        .disabled(history.entries.isEmpty)
                    Spacer(minLength: 4)
                    if let row = matches.first(where: { $0.id == selected }) {
                        GTIconButton(symbol: "trash", label: "Remove from history") {
                            deleteSelected(row, from: matches)
                        }
                        GTIconButton(symbol: "doc.on.doc", label: "Copy command") {
                            copyToolText(row.command); message = "Copied command"; messageError = false
                        }
                        Button("Insert") {
                            if ctx.terminal?.insertCommand(row.command) == true { close() }
                            else { message = "Select an idle shell prompt, or copy the command."; messageError = true }
                        }
                        .buttonStyle(.gtSecondaryCompact)
                        .disabled(ctx.terminal == nil)
                        .help("Insert at this prompt without running")
                        Button("Open") { open(row) }
                            .buttonStyle(.gtPrimaryCompact)
                            .keyboardShortcut(.defaultAction)
                            .help("Jump to the original output")
                    }
                }
            }
        }
        .onChange(of: filter) { _ in selected = matches.first?.id; clearing = false }
        .onChange(of: status) { _ in selected = matches.first?.id; clearing = false }
        .onChange(of: selected) { _ in message = ""; messageError = false; clearing = false }
        .onAppear {
            if selected == nil { selected = matches.first?.id }
            if let window = ctx.anchor?.window, let page = ToolPanels.shared.surface(in: window)?.current,
               page.title == "Command History" {
                page.onEscape = {
                    guard clearing else { return false }
                    clearing = false
                    return true
                }
            }
        }
    }
}

extension TerminalView {
    func commandRows(_ command: CommandMark) -> Range<Int>? {
        guard let start = command.outputrow, let end = command.endrow, end >= start else { return nil }
        return start..<end
    }

    func output(of command: CommandMark, limit: Int? = 262144) -> String {
        guard let rows = commandRows(command) else { return "" }
        return capturedText(from:rows.lowerBound,to:rows.upperBound - 1,limit:limit)
    }
}

@MainActor
struct TerminalFind: View {
    let terminal: TerminalView
    let close: () -> Void
    @State private var query = ""
    @State private var searched = ""
    @State private var found = false

    private func step(_ delta: Int) {
        found = terminal.find(query,direction:delta,reset:searched != query)
        searched = query
    }

    var body: some View {
        HStack(spacing: 6) {
            PaletteSearch(query: $query, navigate: step,
                          run: { step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) },
                          close: close, placeholder: "Search scrollback")
                .frame(height: 26)
            if !query.isEmpty && query == searched && !found {
                Text("No match")
                    .font(.system(size: 11))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                    .fixedSize()
            }
            GTIconButton(symbol: "chevron.up", label: "Previous match (⇧↩)", size: 24, symbolSize: 11) { step(-1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(query.isEmpty)
            GTIconButton(symbol: "chevron.down", label: "Next match (↩)", size: 24, symbolSize: 11) { step(1) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(query.isEmpty)
        }.onAppear {
            guard let window = terminal.window, let page = ToolPanels.shared.surface(in:window)?.current,
                  page.title == "Find in Terminal", page.anchor === terminal else { return }
            // After wrapping changes the old cell coordinates are invalid.
            page.onReflow = {
                if !query.isEmpty, terminal.selectedText.isEmpty { step(1) }
            }
            page.onReveal = { [weak page] in page?.gridChanged() }
        }.task(id:query) {
            try? await Task.sleep(nanoseconds:130_000_000)
            if !Task.isCancelled && searched != query { step(1) }
        }
    }
}

@MainActor
func showInspector(ctx: ToolContext, terminal: TerminalView) {
    let mark = terminal.activeCommand()
    terminal.inspectMark = nil
    let text = mark.map { terminal.output(of:$0) } ?? ""
    ToolPanels.shared.show("Command Output", size:NSSize(width:740,height:350), in:terminal) {
        OutputPanel(ctx:ctx,terminal:terminal,initial:mark,initialText:text,close:$0)
    }
}

@MainActor
private struct OutputPanel: View {
    let ctx: ToolContext
    let terminal: TerminalView
    let initial: CommandMark?
    let initialText: String
    let close: () -> Void
    @State private var query = ""
    @State private var marks = [CommandMark]()
    @State private var choiceID: String?
    @State private var choiceStarted: Int64 = 0
    @State private var fallbackMark: CommandMark?
    @State private var snapshot = ""
    @State private var rows = 0..<0
    @State private var matches = [[Int]]()
    @State private var hoveredMatch: Int?
    @State private var notice = ""
    @State private var initialized = false
    private var current: CommandMark? {
        if let choiceID, let found = marks.first(where: { $0.streamid == choiceID }) { return found }
        if choiceStarted != 0, let found = marks.first(where: { $0.started == choiceStarted }) { return found }
        return fallbackMark
    }
    private func capture() {
        guard let screen = terminal.screen else { return }
        rows = current.flatMap { terminal.commandRows($0) } ?? (-screen.history..<screen.rows)
        snapshot = terminal.capturedText(from: rows.lowerBound, to: rows.upperBound - 1)
        notice = ""
    }
    private func go(_ line: [Int]) {
        let id = current?.streamid
        let oldFirst = rows.lowerBound
        close()
        // Releasing a docked inspector restores the PTY height. Resolve the
        // original command after that resize before selecting a matching line.
        let first = id.flatMap { streamID in terminal.retainedCommands().first { $0.streamid == streamID }?.outputrow }
        let shift = (first ?? oldFirst) - oldFirst
        terminal.jump(to: line[0] + shift)
        terminal.selectRows((line[0] + shift)..<(line[1] + shift + 1))
    }
    private func choose(_ index: Int) {
        guard marks.indices.contains(index) else { return }
        let id = marks[index].streamid
        let retained = terminal.retainedCommands()
        guard let command = retained.first(where: { $0.streamid == id }) else {
            notice = "The command has left scrollback."
            return
        }
        marks = retained
        choiceID = command.streamid
        choiceStarted = command.started
        fallbackMark = command
        terminal.jump(to: command)
        capture()
    }
    private func copyAll() {
        if let current {
            guard let command = terminal.retainedCommands().first(where: { $0.streamid == current.streamid }) else {
                copyToolText(snapshot)
                notice = "Output expired. Copied the retained preview."
                return
            }
            copyToolText(terminal.output(of: command, limit: nil))
        } else if let screen = terminal.screen {
            copyToolText(terminal.capturedText(from: -screen.history, to: screen.rows - 1, limit: nil))
        }
        notice = "Copied output"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let current {
                let index = marks.firstIndex(of: current)
                HStack(spacing: 6) {
                    if let index {
                        GTIconButton(symbol: "chevron.left", label: "Previous command", size: 24, symbolSize: 10.5) { choose(index - 1) }
                            .disabled(index == 0)
                        GTIconButton(symbol: "chevron.right", label: "Next command", size: 24, symbolSize: 10.5) { choose(index + 1) }
                            .disabled(index == marks.count - 1)
                    }
                    Text(current.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(nsColor: Chrome.text))
                        .lineLimit(1)
                        .help(current.text)
                    Spacer()
                    Text(current.status)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(current.failed ? .red : Color(nsColor: Chrome.secondary))
                }
            }
            GTSearchField("Search output", text: $query) {
                if !query.isEmpty {
                    Text("\(matches.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                }
            }
            .onSubmit { if let first = terminal.search(query, rows: rows).first { go(first) } }
            if query.isEmpty {
                GeometryReader { size in
                    ScrollView([.vertical, .horizontal]) {
                        Text(snapshot.isEmpty ? "No output recorded." : snapshot)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(snapshot.isEmpty ? Color(nsColor: Chrome.secondary) : Color(nsColor: Chrome.text))
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(minWidth: size.size.width, minHeight: size.size.height, alignment: .topLeading)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Chrome.panel)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 1))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(matches.enumerated()), id: \.offset) { idx, line in
                            Button { go(line) } label: {
                                Text(terminal.capturedText(from: line[0], to: line[1]))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(Color(nsColor: Chrome.text))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(hoveredMatch == idx ? Color(nsColor: Chrome.hover) : .clear))
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                if inside { hoveredMatch = idx } else if hoveredMatch == idx { hoveredMatch = nil }
                            }
                        }
                    }
                    .padding(6)
                }
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Chrome.panel)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 1))
            }
            if !notice.isEmpty {
                Text(notice).font(.system(size: 11.5)).foregroundColor(Color(nsColor: Chrome.secondary))
            }
            HStack(spacing: 6) {
                Button("Copy Output", action: copyAll)
                    .buttonStyle(.gtSecondaryCompact)
                    .disabled(snapshot.isEmpty)
                Spacer()
                if let current {
                    Button("Jump") {
                        guard terminal.retainedCommands().contains(where: { $0.streamid == current.streamid }) else {
                            notice = "The command has left scrollback."; return
                        }
                        close()
                        if let mark = terminal.retainedCommands().first(where: { $0.streamid == current.streamid }) {
                            terminal.jump(to: mark)
                        }
                    }
                    .buttonStyle(.gtSecondaryCompact)
                    GTIconButton(symbol: "doc.on.doc", label: "Copy command") {
                        copyToolText(current.text); notice = "Copied command"
                    }
                    Button("Insert") {
                        if terminal.insertCommand(current.text) { close() }
                        else { notice = "Wait for an idle shell before inserting a command." }
                    }
                    .buttonStyle(.gtSecondaryCompact)
                    let task = current.failed ? "fix" : "explain"
                    Button(task.capitalized) { showCommandAI(ctx: ctx, mode: task, command: current, captured: snapshot) }
                        .buttonStyle(.gtPrimaryCompact)
                }
            }
        }
        .task(id: "\(choiceID ?? ""):\(choiceStarted):\(query)") {
            guard !query.isEmpty else { matches.removeAll(); return }
            try? await Task.sleep(nanoseconds: 140_000_000)
            if !Task.isCancelled { matches = terminal.search(query, rows: rows) }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            marks = terminal.retainedCommands()
            if let initial {
                choiceID = initial.streamid
                choiceStarted = initial.started
                fallbackMark = initial
                snapshot = initialText
                rows = current.flatMap { terminal.commandRows($0) } ?? 0..<0
            } else if let last = marks.last {
                choiceID = last.streamid
                choiceStarted = last.started
                fallbackMark = last
                capture()
            } else {
                capture()
                notice = "No command markers yet. Showing terminal scrollback."
            }
        }
    }
}
