// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

@MainActor
struct Connections: View {
    let ctx: ToolContext
    let close: () -> Void
    @State private var hosts = [String]()
    @State private var statuses = [String: ToolData]()
    @State private var host = ""
    @State private var user = ""
    @State private var port = ""
    @State private var durable: Bool?
    @State private var error = ""
    @State private var pending: Task<Void,Never>?
    @State private var observation: UUID?

    private var name: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var status: ToolData { statuses[name] ?? [:] }
    private var supportsDurable: Bool {
        !name.isEmpty && name != "local" && !name.hasPrefix("local:") && !name.hasPrefix("wsl://")
    }
    private var keepShell: Binding<Bool> {
        Binding(get: {
            guard supportsDurable else { return false }
            return durable ?? (WorkspaceManager.preferences.resolve(["connection": name])["term:durable"] as? Bool ?? true)
        }, set: { durable = $0 })
    }

    private func update(_ info: ToolData) {
        guard let key = info["connection"] as? String, !key.isEmpty, key != "local" else { return }
        statuses[key] = info
        if !hosts.contains(key) { hosts.append(key) }
    }

    private func connect(_ view: String) {
        let target = name
        guard !target.isEmpty else { return }
        let override = supportsDurable ? durable : nil
        error = ""
        pending = Task {
            defer { pending = nil }
            do {
                var keywords: ToolData = [:]
                if !user.isEmpty { keywords["ssh:user"] = user }
                if !port.isEmpty {
                    guard let value = Int(port), (1...65535).contains(value) else { throw WaveError("Invalid port") }
                    keywords["ssh:port"] = port
                }
                if !keywords.isEmpty {
                    _ = try await ctx.client.rpc("setconnectionsconfig", ["host":target, "metamaptype":keywords])
                }
                _ = try await ctx.client.rpc("connconnect", ["host":target, "keywords":keywords, "logblockid":ctx.blockID])
                try Task.checkCancellation()
                var meta: ToolData = ["view":view, "connection":target]
                if view == "term" {
                    meta["controller"] = "shell"
                    if let override { meta["term:durable"] = override }
                }
                ctx.open(meta)
                close()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func manage(_ action: String) {
        let target = name
        pending = Task {
            defer { pending = nil }
            do {
                let data: Any
                if action == "conndisconnect" { data = target }
                else { data = ["connname":target, "logblockid":ctx.blockID] }
                _ = try await ctx.client.rpc(action, data)
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment: .leading) {
            TextField("SSH alias or user@host", text: $host).onSubmit { if pending == nil { connect("term") } }
            HStack {
                TextField("User override", text: $user)
                TextField("Port", text: $port).frame(width: 68)
                Toggle("Keep shell across disconnects", isOn: keepShell)
                    .disabled(!supportsDurable)
                    .onChange(of: name) { _ in durable = nil }
            }
            List(hosts.filter { name.isEmpty || $0.localizedCaseInsensitiveContains(name) }, id: \.self) { item in
                Button { host = item; port = ""; user = "" } label: {
                    HStack { Text(item); Spacer(); Text(statuses[item]?["status"] as? String ?? "").foregroundStyle(.secondary) }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            let detail = error.isEmpty ? (status["wsherror"] as? String ?? status["error"] as? String ?? "") : error
            if !detail.isEmpty { Text(detail).lineLimit(4).textSelection(.enabled) }
            if pending != nil {
                HStack { ProgressView().controlSize(.small); Text(status["status"] as? String ?? "Connecting…"); Spacer()
                    Button("Cancel") { pending?.cancel() } }
            } else {
                HStack {
                    Menu("Connection") {
                        Button("Install or Update Helper…") {
                            if confirmAction("Install GenieTerm on \(name)?", "This updates the remote helper for this connection.") { manage("connreinstallwsh") }
                        }
                        Button("Disconnect…") {
                            if confirmAction("Disconnect \(name)?", "Active tunnels and non-durable shells will disconnect.") { manage("conndisconnect") }
                        }
                    }.fixedSize()
                    Spacer()
                    Button("Host") { connect("host") }
                    Button("Files") { connect("preview") }
                    Button("Open Shell") { connect("term") }.keyboardShortcut(.defaultAction)
                }.disabled(name.isEmpty)
            }
        }.task {
            host = ctx.host
            observation = ctx.client.observe("connchange") { event in
                if let info = event["data"] as? ToolData { update(info) }
            }
            do {
                hosts = try await ctx.client.rpc("connlist", NSNull()) as? [String] ?? []
                let statuses = try await ctx.client.rpc("connstatus", NSNull()) as? [ToolData] ?? []
                statuses.forEach(update)
            } catch { self.error = error.localizedDescription }
        }.onDisappear {
            pending?.cancel()
            if let observation { ctx.client.removeObserver(observation) }
        }
    }
}

struct NativeSession: Identifiable {
    let id, block, host, command, status: String
    let connected, exited: Bool

    init(_ job: ToolData, live: Set<String>) {
        id = job["oid"] as? String ?? ""
        block = job["attachedblockid"] as? String ?? ""
        host = job["connection"] as? String ?? ""
        command = job["cmd"] as? String ?? "Shell"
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
    @State private var pending = false
    @State private var selection: String?
    @State private var refresh = UUID()
    @State private var subscriptions = [UUID]()

    private func act(_ row: NativeSession, command: String?) {
        pending = true
        Task {
            defer { pending = false; refresh = UUID() }
            do {
                if let command {
                    if command == "jobcontrollerreconnectjob" {
                        _ = try await ctx.client.rpc("connensure", ["connname": row.host])
                    }
                    _ = try await ctx.client.rpc(command, row.id)
                    if command != "jobcontrollerreconnectjob" { return }
                }
                if row.block.isEmpty {
                    ctx.open(["action":"attach-job", "jobid":row.id, "connection":row.host])
                } else { ctx.open(["blockid":row.block]) }
                close()
            } catch { self.error = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            if rows.isEmpty { Text("No durable sessions in this profile").foregroundStyle(.secondary) }
            List(rows, selection: $selection) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.command).lineLimit(1)
                        Text(row.host + "   " + row.id.prefix(8)).foregroundStyle(.secondary)
                    }
                    Spacer(); Text(row.status)
                }.tag(row.id)
            }
            if !error.isEmpty { Text(error).textSelection(.enabled) }
            HStack {
                Button("Refresh") { error = ""; refresh = UUID() }
                if pending { ProgressView().controlSize(.small) }
                Spacer()
                if let row = rows.first(where: { $0.id == selection }) {
                    if !row.exited {
                        Button("End Session…") {
                            if confirmAction("End this shell?", row.host + "  " + row.command) { act(row, command:"jobcontrollerexitjob") }
                        }
                    }
                    Button("Open") { act(row, command:nil) }
                    if !row.connected && !row.exited {
                        Button("Reconnect") { act(row, command:"jobcontrollerreconnectjob") }
                    }
                }
            }.disabled(pending)
        }
        .onAppear {
            subscriptions = ["connchange", "jobstatus", "native:reconnected"].map { name in
                ctx.client.observe(name) { _ in refresh = UUID() }
            }
        }
        .onDisappear { subscriptions.forEach(ctx.client.removeObserver); subscriptions = [] }
        .task(id: refresh) {
            do {
                let jobs = try await ctx.client.rpc("jobcontrollerlist", NSNull()) as? [ToolData] ?? []
                let live = Set(try await ctx.client.rpc("jobcontrollerconnectedjobs", NSNull()) as? [String] ?? [])
                try Task.checkCancellation()
                rows = jobs.map { NativeSession($0, live: live) }.filter { all || $0.host == ctx.host }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
