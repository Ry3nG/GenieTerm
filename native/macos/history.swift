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
            let threshold = meta["term:notifyafter"] as? Double ?? WorkspaceManager.settings["term:notifyafter"] as? Double ?? 10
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
    @State private var message = ""
    private var rows: [HistoryEntry] {
        history.entries.filter { entry in
            (status == "all" || status == entry.status) &&
            (filter.isEmpty || [entry.command, entry.cwd, entry.connection].contains { $0.localizedCaseInsensitiveContains(filter) })
        }
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("Search commands, hosts or folders", text: $filter)
                Picker("", selection: $status) {
                    ForEach(["all", "success", "failed", "unknown"], id: \.self) { Text($0.capitalized) }
                }.frame(width: 136)
            }
            List(rows, selection: $selected) { entry in
                VStack(alignment: .leading) {
                    Text(entry.command).font(.system(.body, design: .monospaced)).lineLimit(2)
                    Text([entry.connection.isEmpty ? "Local" : entry.connection, entry.cwd, entry.status].joined(separator: "   "))
                        .foregroundStyle(.secondary)
                }.tag(entry.id)
            }
            if !history.error.isEmpty || !message.isEmpty { Text(history.error + message).foregroundStyle(.secondary) }
            HStack {
                Button("Clear History…") {
                    if confirmAction("Clear command history?", "This removes all entries from this native profile.") { history.remove(nil) }
                }
                Spacer()
                if let row = rows.first(where: { $0.id == selected }) {
                    Button("Remove") { history.remove(row.id) }
                    Button("Copy") { copyToolText(row.command) }
                    Button("Open") {
                        if row.blockid == ctx.blockID {
                            guard let terminal = ctx.terminal, let mark = terminal.retainedCommands().first(where: {
                                ($0.streamid == row.streamid || $0.started == row.startts) && $0.text == row.command
                            }) else { message = "The original output is no longer in scrollback."; return }
                            terminal.jump(to: mark.row)
                        } else {
                            ctx.open(["blockid": row.blockid, "startts": row.startts, "command": row.command, "streamid": row.streamid ?? ""])
                        }
                        close()
                    }
                    Button("Insert") {
                        if ctx.terminal?.insertCommand(row.command) == true { close() }
                        else { message = "Select an idle shell prompt, or copy the command." }
                    }.disabled(ctx.terminal == nil)
                }
            }
        }
    }
}

extension TerminalView {
    func output(of command: CommandMark) -> String {
        guard let screen else { return "" }
        let marks = retainedCommands()
        let next = marks.first { $0.row > command.row }
        let end = next.map { $0.row - 1 } ?? (screen.cursor.row - screen.offset - (screen.atprompt ? 1 : 0))
        return capturedText(from: max(-screen.history, command.row + 1), to: end)
    }
}

@MainActor
struct OutputPanel: View {
    let ctx: ToolContext
    let terminal: TerminalView
    let inspect: Bool
    let close: () -> Void
    @State private var query = ""
    @State private var marks = [CommandMark]()
    @State private var choice: Int64 = 0
    @State private var snapshot = ""
    @State private var rows = 0..<0
    @State private var matches = [[Int]]()
    private var current: CommandMark? { marks.first { $0.started == choice } }
    private func capture() {
        guard let screen = terminal.screen else { return }
        let start = current.map { $0.row + 1 } ?? -screen.history
        snapshot = current.map { terminal.output(of: $0) } ?? terminal.capturedText(from: start, to: screen.rows - 1)
        let end = current.flatMap { mark in marks.first { $0.row > mark.row }?.row }
            ?? (inspect && screen.atprompt ? screen.cursor.row - screen.offset : screen.rows)
        rows = start..<max(start, end)
    }
    var body: some View {
        VStack {
            if inspect && !marks.isEmpty {
                Picker("Command", selection: $choice) {
                    ForEach(marks, id: \.started) { Text($0.text).lineLimit(1).tag($0.started) }
                }.onChange(of: choice) { _ in capture() }
                if let current {
                    let status = current.exitcode.map { "Exit \($0)" } ?? (current.running ? "Running" : "Finished")
                    Text(status + "   " + (URL(string: current.directory)?.path ?? ""))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TextField("Search retained output", text: $query)
            if query.isEmpty {
                ScrollView([.vertical,.horizontal]) {
                    Text(snapshot).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(matches, id: \.self) { line in
                    Button { terminal.jump(to: line[0]); close() } label: {
                        Text(terminal.capturedText(from: line[0], to: line[1])).font(.system(.body, design: .monospaced))
                    }.buttonStyle(.plain)
                }
                Text("\(matches.count) matching lines").foregroundStyle(.secondary)
            }
            HStack {
                Button("Copy Output") { copyToolText(snapshot) }
                Spacer()
                if let current {
                    Button("Jump") { terminal.jump(to: current.row); close() }
                    Button("Copy Command") { copyToolText(current.text) }
                    Button("Insert") { if terminal.insertCommand(current.text) { close() } }
                    let task = (current.exitcode ?? 0) == 0 ? "explain" : "fix"
                    Button(task.capitalized + " with AI") {
                        ToolPanels.shared.show("Command AI", size: NSSize(width: 688, height: 600)) {
                            AIComposer(ctx: ctx, close: $0, mode: task, command: current, captured: snapshot)
                        }
                    }
                }
            }
        }.task(id: "\(choice):\(query)") {
            guard !query.isEmpty else { matches.removeAll(); return }
            try? await Task.sleep(nanoseconds: 140_000_000)
            if !Task.isCancelled { matches = terminal.search(query, rows: rows) }
        }.onAppear {
            if inspect {
                marks = terminal.retainedCommands()
                choice = marks.first { $0.streamid == terminal.inspectMark }?.started ?? marks.last?.started ?? 0
                terminal.inspectMark = nil
            }
            capture()
        }
    }
}
