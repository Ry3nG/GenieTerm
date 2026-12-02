// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

// Never move custom commands to another machine. Selecting a host from such
// a pane opens a shell beside it.
func canChangeConnection(_ meta: ToolData) -> Bool {
    let view = meta["view"] as? String ?? ""
    if view == "term" {
        let custom = meta.contains { key, value in
            !(value is NSNull) && (key == "cmd" || key == "cmd:env" || key == "cmd:args" || key.hasPrefix("cmd:initscript"))
        }
        return meta["controller"] as? String == "shell" && !custom
    }
    return ["host", "sysinfo", "processviewer", "preview", "codeeditor"].contains(view)
}

extension WorkspaceManager {
    func changeConnection(_ target: String, pane: BlockPane, tab: WorkspaceTab, window: WorkspaceWindow) async throws {
        let name = target == "local" ? "" : target
        guard canChangeConnection(pane.meta) else {
            try await addBlock(["view": "term", "controller": "shell", "connection": name], in: window)
            return
        }
        // Use ordinary navigation to keep the transfer queue, protect edits and
        // update saved metadata only once the new folder has opened.
        if let files = pane.body as? NativeFilesView {
            if files.location.connection != name { files.navigate(FileLocation("~", connection: name), edit: false) }
            return
        }
        guard name != blockConnection(pane.object) else { return }
        guard pane.lifecycle?.canClose() != false else { return }
        if let terminal = pane.terminal {
            let count = try await client.rpc("durablejobcount", ["blockids": [pane.id]]) as? Int
            guard let count else { throw WaveError("Cannot verify this terminal’s session.") }
            let grid = terminal.currentGrid()
            if count > 0 || grid?.altscreen == true || grid?.latest?.running == true {
                guard confirmAction("Switch to \(name.isEmpty ? "this Mac" : name)?",
                                    "This ends the current shell and stops its programs. Choose New Shell to keep this session.") else { return }
            }
        }
        let meta: ToolData = ["connection": name.isEmpty ? NSNull() as Any : name, "cmd:cwd": NSNull()]
        let grid = pane.terminal?.currentGrid()
        _ = try await client.rpc("setmeta", ["oref":"block:" + pane.id, "meta": meta])
        let block = try await object("block:" + pane.id)
        // Stop the old reader before changing PTYs. Remount synchronously
        // so the split view is never displayed with a missing child.
        pane.terminal?.close()
        var failure: Error?
        if let grid {
            do {
                // A normal attach preserves an exited shell. Switching must
                // start the new controller even if the previous shell exited.
                _ = try await client.rpc("controllerresync", [
                    "tabid":tab.id, "blockid":pane.id, "rtopts":["termsize":["rows":grid.rows,"cols":grid.cols]]])
            } catch { failure = error }
        }
        let current = (pane.object["version"] as? Int ?? 0) > (block["version"] as? Int ?? 0) ? pane.object : block
        let frame = pane.body.bounds
        dispose(pane.id, from: tab)
        try mount(current, id:pane.id, in:tab, frame:frame)
        tab.rebuild()
        window.host.show(tab)
        updateTitles(window)
        if let failure { throw failure }
    }
}

struct SSHDisplay {
    var label: String
    var order: Int
    var hidden: Bool

    init(_ config: ToolData) {
        label = (config["display:name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        order = config["display:order"] as? Int ?? 0
        hidden = config["display:hidden"] as? Bool ?? false
    }

    static func matching(_ hosts: [String], config: [String: SSHDisplay], query: String) -> [String] {
        let remote = Set(hosts).filter { host in
            !host.isEmpty && host != "local" && config[host]?.hidden != true &&
                (query.isEmpty || host.localizedCaseInsensitiveContains(query) ||
                 config[host]?.label.localizedCaseInsensitiveContains(query) == true)
        }.sorted { lhs, rhs in
            let l = config[lhs]?.order ?? 0, r = config[rhs]?.order ?? 0
            if l != r { return l < r }
            let a = config[lhs]?.label ?? "", b = config[rhs]?.label ?? ""
            let result = (a.isEmpty ? lhs : a).localizedStandardCompare(b.isEmpty ? rhs : b)
            return result == .orderedSame ? lhs < rhs : result == .orderedAscending
        }
        return (query.isEmpty || "This Mac · Local".localizedCaseInsensitiveContains(query) ? ["local"] : []) + remote
    }
}

@MainActor
struct Connections: View {
    let ctx: ToolContext
    let close: () -> Void
    @State private var hosts = [String]()
    @State private var names = [String: SSHDisplay]()
    @State private var statuses = [String: ToolData]()
    @State private var host = ""
    @State private var user = ""
    @State private var port = ""
    @State private var durable: Bool?
    @State private var error = ""
    @State private var pending: Task<Void,Never>?
    @State private var activity = ""
    @State private var listError = ""
    @State private var refresh = UUID()
    @State private var observation: UUID?
    @State private var expanded = false
    @State private var selection: String?
    @State private var hover: String?

    private var current: String { ctx.host.isEmpty ? "local" : ctx.host }
    private var query: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var choices: [String] {
        var matches = SSHDisplay.matching(hosts, config: names, query: query)
        if !query.isEmpty && !matches.contains(query) && !query.contains(where: \.isWhitespace) {
            matches.append(query)
        }
        return matches
    }
    private var name: String {
        if let selection, choices.contains(selection) { return selection }
        if hosts.contains(query), choices.contains(query) { return query }
        return choices.first ?? ""
    }
    private var status: ToolData { statuses[name] ?? [:] }
    private var supportsDurable: Bool {
        !name.isEmpty && name != "local" && !name.hasPrefix("local:") && !name.hasPrefix("wsl://")
    }
    private var keepShell: Binding<Bool> {
        Binding(get: {
            durable ?? (WorkspaceManager.preferences.resolve(["connection": name])["term:durable"] as? Bool ?? true)
        }, set: { durable = $0 })
    }

    private func update(_ info: ToolData) {
        guard let key = info["connection"] as? String, !key.isEmpty, key != "local" else { return }
        statuses[key] = info
        if !hosts.contains(key) { hosts.append(key) }
    }

    private func connect(_ view: String, target: String) {
        guard pending == nil, !target.isEmpty else { return }
        let useOptions = expanded && name == target && supportsDurable
        let override = useOptions ? durable : nil
        let newUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let newPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        selection = target
        error = ""
        activity = "Connecting to " + target
        pending = Task {
            defer { pending = nil }
            do {
                var keywords: ToolData = [:]
                if useOptions, !newUser.isEmpty { keywords["ssh:user"] = newUser }
                if useOptions, !newPort.isEmpty {
                    guard let value = Int(newPort), (1...65535).contains(value) else { throw WaveError("Use a port between 1 and 65535.") }
                    keywords["ssh:port"] = String(value)
                }
                if !keywords.isEmpty {
                    _ = try await ctx.client.rpc("setconnectionsconfig", ["host":target, "metamaptype":keywords])
                    try Task.checkCancellation()
                    _ = try await ctx.client.rpc("connconnect", ["host":target, "keywords":keywords, "logblockid":ctx.blockID])
                } else if target != "local" {
                    _ = try await ctx.client.rpc("connensure", ["connname":target, "logblockid":ctx.blockID])
                }
                try Task.checkCancellation()
                close()
                if view == "switch" {
                    if target != current || !canChangeConnection(ctx.meta) {
                        ctx.open(["action":"change-connection", "value":target])
                    } else if target != "local", ctx.terminal != nil { ctx.open(["action":"reconnect"]) }
                } else {
                    var meta: ToolData = ["view":view, "connection":target == "local" ? "" : target]
                    if view == "term" {
                        meta["controller"] = "shell"
                        if let override { meta["term:durable"] = override }
                    }
                    if view == "preview" { meta["file"] = target == current ? ctx.cwd : "~" }
                    ctx.open(meta)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func manage(_ action: String) {
        let target = name
        guard !target.isEmpty, pending == nil else { return }
        error = ""
        activity = action == "conndisconnect" ? "Disconnecting " + target : "Updating helper on " + target
        pending = Task {
            defer { pending = nil }
            do {
                let data: Any
                if action == "conndisconnect" { data = target }
                else { data = ["connname":target, "logblockid":ctx.blockID] }
                _ = try await ctx.client.rpc(action, data)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func row(_ item: String, selected: Bool) -> some View {
        let local = item == "local"
        let known = local || hosts.contains(item)
        let label = names[item]?.label ?? ""
        let state = local ? "connected" : (statuses[item]?["status"] as? String ?? "")
        return HStack(spacing: 6) {
            Button {
                if expanded { selection = item }
                else { connect("switch", target: item) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: local ? "desktopcomputer" : known ? "server.rack" : "plus")
                        .foregroundColor(Color(nsColor: Chrome.accent)).frame(width:18)
                    VStack(alignment:.leading, spacing:1) {
                        Text(local ? "This Mac" : label.isEmpty ? item : label).fontWeight(.medium)
                        if !label.isEmpty { Text(item).font(.caption).foregroundStyle(.secondary) }
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                    if !known { Text("New SSH").font(.caption).foregroundStyle(.secondary) }
                    if item == current { Text("Current").font(.caption).foregroundStyle(.secondary) }
                    if !state.isEmpty {
                        Circle().fill(state == "connected" ? Color.green : state == "error" ? .red : .secondary)
                            .frame(width:6,height:6).help(state).accessibilityLabel(state)
                    }
                }.frame(maxWidth:.infinity,minHeight:32).contentShape(Rectangle())
            }.accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                expanded = selected ? !expanded : true
                selection = item
            } label: {
                Image(systemName:"slider.horizontal.3").foregroundStyle(.secondary)
                    .frame(width:26,height:26).contentShape(Rectangle())
            }.help("Connection options").accessibilityLabel("Connection options for " + item)
        }.buttonStyle(.plain).padding(.horizontal,9).padding(.vertical,2)
            .background(RoundedRectangle(cornerRadius:7).fill(selected ? Color(nsColor:Chrome.accent).opacity(0.14)
                : hover == item ? Color(nsColor:Chrome.hover) : .clear))
            .onHover { if $0 { hover = item } else if hover == item { hover = nil } }
    }
    private var options: some View {
        VStack(alignment:.leading, spacing:9) {
            if supportsDurable {
                HStack {
                    TextField("SSH user", text: $user).accessibilityLabel("SSH user")
                    TextField("SSH port", text: $port).frame(width:75).accessibilityLabel("SSH port")
                }
                if !user.isEmpty || !port.isEmpty {
                    Text("Connecting saves these overrides for \(name).").lineLimit(2).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Keep new shells running after disconnect", isOn: keepShell).toggleStyle(.checkbox)
                HStack {
                    Button("Update Helper…") {
                        if confirmAction("Install GenieTerm on \(name)?", "This updates the remote helper.") { manage("connreinstallwsh") }
                    }
                    if status["status"] as? String == "connected" {
                        Button("Disconnect…") {
                            if confirmAction("Disconnect \(name)?", "Active tunnels and non-durable shells will disconnect.") { manage("conndisconnect") }
                        }
                    }
                }.buttonStyle(.link)
            }
            HStack {
                Button("Host") { connect("host",target:name) }
                Button("Files") { connect("preview",target:name) }
                Button("New Shell") { connect("term",target:name) }
                Spacer()
                if canChangeConnection(ctx.meta) {
                    Button("Switch Here") { connect("switch",target:name) }.buttonStyle(.borderedProminent)
                }
            }
        }.controlSize(.small).disabled(name.isEmpty || pending != nil)
    }
    var body: some View {
        let items = choices
        let target = name
        VStack(alignment:.leading,spacing:9) {
            PaletteSearch(query: $host, navigate: { delta in
                guard pending == nil, !items.isEmpty else { return }
                let index = items.firstIndex(of: target) ?? 0
                selection = items[(index + delta + items.count) % items.count]
            }, run: { connect("switch", target: name) }, close: close, placeholder: "Find a host or enter user@host")
                .frame(height: 26).disabled(pending != nil)
                .onChange(of: query) { text in selection = text.isEmpty ? current : nil; error = "" }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        if items.isEmpty {
                            Text("No matching hosts. Enter user@host without spaces to add a connection.")
                                .foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(items,id:\.self) { item in row(item, selected:item == target) }
                    }
                }.disabled(pending != nil)
                    .onChange(of:target) { _ in
                        proxy.scrollTo(target)
                        user = ""; port = ""; durable = nil
                        if pending == nil { error = "" }
                    }
            }
            if !listError.isEmpty {
                HStack {
                    Text(listError).lineLimit(2).help(listError).textSelection(.enabled).foregroundStyle(.orange)
                    Spacer()
                    Button("Retry") { refresh = UUID() }.disabled(pending != nil)
                }.controlSize(.small)
            }
            let detail = [error, status["error"] as? String ?? "", status["wsherror"] as? String ?? ""]
                .first(where: { !$0.isEmpty }) ?? ""
            if !detail.isEmpty { Text(detail).lineLimit(3).foregroundColor(.orange).textSelection(.enabled).help(detail) }
            Divider()
            if pending != nil {
                HStack { ProgressView().controlSize(.small); Text(activity).lineLimit(1).truncationMode(.middle)
                    Spacer(); Button("Cancel") { pending?.cancel() } }
            } else if expanded { options }
            else {
                HStack {
                    Text(canChangeConnection(ctx.meta) ? "↩   Use in this pane" : "↩   Open in a new pane")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("New Shell") { connect("term",target:target) }.disabled(target.isEmpty)
                    Button("Options") { expanded = true }.disabled(target.isEmpty)
                }.controlSize(.small)
            }
        }.onAppear {
            if selection == nil && query.isEmpty { selection = current }
            if current != "local", !hosts.contains(current) { hosts.append(current) }
            if let window = ctx.anchor?.window,
               let page = ToolPanels.shared.surface(in:window)?.current, page.title == "SSH Connections" {
                page.onEscape = {
                    if let pending { pending.cancel(); return true }
                    if expanded { expanded = false; return true }
                    return false
                }
            }
            if let observation { ctx.client.removeObserver(observation) }
            observation = ctx.client.observe("connchange") { event in
                if let info = event["data"] as? ToolData { update(info) }
            }
        }.task(id: refresh) {
            listError = ""
            do {
                let config = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
                names = (config?["connections"] as? [String:ToolData] ?? [:]).mapValues(SSHDisplay.init)
                let list = try await ctx.client.rpc("connlist", NSNull()) as? [String] ?? []
                hosts = Array(Set(list + hosts))
                let statuses = try await ctx.client.rpc("connstatus", NSNull()) as? [ToolData] ?? []
                statuses.forEach(update)
            } catch { if !Task.isCancelled { listError = "Couldn’t load hosts. " + error.localizedDescription } }
        }.onDisappear {
            pending?.cancel()
            if let observation { ctx.client.removeObserver(observation) }
            observation = nil
        }
    }
}

struct NativeSession: Identifiable {
    let id, block, host, command, status: String
    let connected, exited: Bool
    let started: Date?

    init(_ job: ToolData, live: Set<String>) {
        id = job["oid"] as? String ?? ""
        block = job["attachedblockid"] as? String ?? ""
        host = job["connection"] as? String ?? ""
        command = job["cmd"] as? String ?? "Shell"
        let stamp = job["cmdstartts"] as? Double ?? job["jobmanagerstartts"] as? Double ?? 0
        started = stamp > 0 ? Date(timeIntervalSince1970: stamp / 1000) : nil
        connected = live.contains(id)
        exited = (job["cmdexitts"] as? Int ?? 0) > 0 || job["jobmanagerstatus"] as? String == "done"
        if let code = job["cmdexitcode"] as? Int, exited { status = "Exited (\(code))" }
        else if exited { status = job["jobmanagerdonereason"] as? String ?? "Exited" }
        else { status = connected ? "Connected" : "Disconnected" }
    }
}

@MainActor
struct Sessions: View {
    let ctx: ToolContext
    let close: () -> Void
    let all: Bool
    @State private var rows = [NativeSession]()
    @State private var error = ""
    @State private var pending: Task<Void,Never>?
    @State private var loading = true
    @State private var refresh = UUID()
    @State private var subscriptions = [UUID]()

    private func act(_ row: NativeSession, command: String?) {
        guard pending == nil else { return }
        error = ""
        pending = Task {
            defer { pending = nil; refresh = UUID() }
            do {
                try Task.checkCancellation()
                if let command {
                    if command == "jobcontrollerreconnectjob" {
                        _ = try await ctx.client.rpc("connensure", ["connname": row.host])
                    }
                    try Task.checkCancellation()
                    _ = try await ctx.client.rpc(command, row.id)
                    if command != "jobcontrollerreconnectjob" { return }
                }
                try Task.checkCancellation()
                if row.block.isEmpty {
                    ctx.open(["action":"attach-job", "jobid":row.id, "connection":row.host])
                } else { ctx.open(["blockid":row.block]) }
                close()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func card(_ row: NativeSession) -> some View {
        let tone: Color = row.exited ? .secondary : row.connected ? .green : .orange
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(tone).frame(width: 6, height: 6)
                Text(row.status).fontWeight(.semibold)
                Spacer()
                if let start = row.started {
                    Text(start.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary).lineLimit(1)
                }
            }.font(.caption)
            Text(row.command).font(.system(size: 12, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).help(row.command)
            if all { Text(row.host).lineLimit(1).foregroundStyle(.secondary).font(.caption) }
            if !row.connected && !row.exited {
                Text("Last known session · remote state unverified").foregroundStyle(.secondary).font(.caption)
            }
            HStack {
                Button(row.block.isEmpty ? "Attach" : "Open") { act(row, command:nil) }
                if !row.connected && !row.exited {
                    Button("Reconnect") { act(row, command:"jobcontrollerreconnectjob") }
                }
                Spacer(minLength: 0)
                if !row.exited {
                    Button {
                        if confirmAction("End this shell?", row.host + "  " + row.command) { act(row, command:"jobcontrollerexitjob") }
                    } label: { Image(systemName:"stop.circle") }
                        .accessibilityLabel("End Session").help("End Session")
                }
            }.controlSize(.small).disabled(pending != nil)
        }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Chrome.raised)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(all ? "All hosts" : "Durable sessions").fontWeight(.semibold)
                Spacer()
                if loading || pending != nil { ProgressView().controlSize(.small) }
                Button { error = ""; refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh sessions").accessibilityLabel("Refresh sessions").buttonStyle(.plain)
            }
            if !error.isEmpty { Text(error).lineLimit(3).help(error).textSelection(.enabled).foregroundStyle(.orange) }
            ScrollView {
                LazyVStack(spacing: 7) {
                    if rows.isEmpty && error.isEmpty && !loading {
                        Text(all || !ctx.host.isEmpty ? "No durable sessions yet" : "Durable sessions run on SSH hosts.")
                            .foregroundStyle(.secondary).padding(.vertical, 18)
                    }
                    ForEach(rows) { row in card(row) }
                }
            }
        }
        .onAppear {
            subscriptions = ["connchange", "jobstatus", "native:reconnected"].map { name in
                ctx.client.observe(name) { _ in refresh = UUID() }
            }
        }
        .onDisappear {
            pending?.cancel()
            subscriptions.forEach(ctx.client.removeObserver)
            subscriptions = []
        }
        .task(id: refresh) {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let jobs = try await ctx.client.rpc("jobcontrollerlist", NSNull()) as? [ToolData] ?? []
                let live = Set(try await ctx.client.rpc("jobcontrollerconnectedjobs", NSNull()) as? [String] ?? [])
                try Task.checkCancellation()
                rows = jobs.map { NativeSession($0, live: live) }.filter { all || $0.host == ctx.host }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
