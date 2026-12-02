// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

struct ForwardDefinition: Identifiable {
    let id: String
    var address, name, remote, local: String
    var save, restore: Bool

    init(port: Int = 0, saved: ToolData? = nil) {
        id = saved?["id"] as? String ?? UUID().uuidString
        address = saved?["remotehost"] as? String ?? "127.0.0.1"
        name = saved?["name"] as? String ?? ""
        let r = saved?["remoteport"] as? Int ?? port
        remote = r == 0 ? "" : String(r)
        let l = saved?["localport"] as? Int ?? 0
        local = l == 0 ? "" : String(l)
        save = saved != nil
        restore = saved?["restore"] as? Bool ?? false
    }

    func fields() throws -> ToolData {
        guard let r = Int(remote), (1...65535).contains(r),
              let l = Int(local.isEmpty ? "0" : local), (0...65535).contains(l) else {
            throw WaveError("Use a valid TCP port. Leave the local port empty to assign it automatically.")
        }
        return ["id":id, "name":name.isEmpty ? remote : name, "remotehost":address,
                "remoteport":r, "localport":l, "restore":restore]
    }
}

@MainActor
struct PortsPane: View {
    let ctx: ToolContext
    let host: String
    @State private var listeners = [ToolData]()
    @State private var tunnels = [ToolData]()
    @State private var saved = [ToolData]()
    @State private var filter = ""
    @State private var error = ""
    @State private var definition: ForwardDefinition?
    @State private var refresh = UUID()

    private func reload() async throws {
        if host != "local" {
            tunnels = try await ctx.client.rpc("portforwardlist", ["connname":host]) as? [ToolData] ?? []
            let config = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
            let conn = (config?["connections"] as? ToolData)?[host] as? ToolData
            saved = conn?["conn:services"] as? [ToolData] ?? []
        }
        let response = try await ctx.client.rpc("remotelisteningports", NSNull(), route:"conn:" + host, timeoutMS:8000) as? ToolData
        listeners = response?["ports"] as? [ToolData] ?? []
    }

    private func change(_ method: String, _ payload: ToolData) {
        Task {
            do {
                _ = try await ctx.client.rpc(method, payload)
                error = ""
                refresh = UUID()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func browse(_ port: Int) { ctx.open(["view":"web", "url":"http://127.0.0.1:\(port)"]) }

    private func endpoint(_ item: ToolData) -> String {
        "\(item["remotehost"] as? String ?? ""):\(item["remoteport"] as? Int ?? 0)"
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("Filter listening ports", text: $filter)
                Button("Refresh") { error = ""; refresh = UUID() }
                if host != "local" { Button("Forward…") { definition = ForwardDefinition() } }
            }
            if !error.isEmpty { Text(error).textSelection(.enabled) }
            List {
                if !tunnels.isEmpty {
                    Section("Active Forwards") {
                        ForEach(Array(tunnels.enumerated()), id: \.offset) { _, row in
                            let local = row["localport"] as? Int ?? 0
                            HStack {
                                Text("\(local) → " + endpoint(row) + "  " + (row["status"] as? String ?? ""))
                                    .help(row["error"] as? String ?? "")
                                Spacer()
                                Button("Open") { browse(local) }
                                Button("Stop") { change("portforwardstop", ["id":row["id"] ?? ""]) }
                            }
                        }
                    }
                }
                if !saved.isEmpty {
                    Section("Saved Services") {
                        ForEach(Array(saved.enumerated()), id: \.offset) { _, row in
                            HStack {
                                Text((row["name"] as? String ?? "") + "   " + endpoint(row))
                                Spacer()
                                Button("Start") { change("portforwardstart", row.merging(["connname":host]) { _,b in b }) }
                                Menu("Edit") {
                                    Button("Edit…") { definition = ForwardDefinition(saved:row) }
                                    Button("Forget…") {
                                        if confirmAction("Forget saved service?", endpoint(row)) {
                                            change("updatesavedportservice", ["host":host,"service":row,"remove":true])
                                        }
                                    }
                                }.fixedSize()
                            }
                        }
                    }
                }
                Section("Listening Ports") {
                    ForEach(Array(listeners.enumerated()), id: \.offset) { _, row in
                        let port = row["port"] as? Int ?? 0
                        let label = "\(row["address"] as? String ?? ""):\(port)   \(row["command"] as? String ?? "")"
                        if filter.isEmpty || label.localizedCaseInsensitiveContains(filter) {
                            HStack { Text(label).lineLimit(1); Spacer()
                                if host == "local" { Button("Open") { browse(port) } }
                                else { Button("Forward…") { definition = ForwardDefinition(port:port) } }
                            }
                        }
                    }
                }
            }.buttonStyle(.borderless)
        }.task(id: refresh) {
            do {
                while !Task.isCancelled {
                    try await reload()
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }.sheet(item: $definition) { initial in
            ForwardEditor(ctx: ctx, host:host, initial: initial) { definition = nil; refresh = UUID() }
        }
    }
}

@MainActor
private struct ForwardEditor: View {
    let ctx: ToolContext
    let host: String
    @State var initial: ForwardDefinition
    let close: () -> Void
    @State private var error = ""
    @State private var busy = false
    private func apply(start: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                var service = try initial.fields()
                if initial.save { _ = try await ctx.client.rpc("updatesavedportservice", ["host":host,"service":service]) }
                if start {
                    service["connname"] = host
                    _ = try await ctx.client.rpc("portforwardstart", service)
                }
                close()
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        Form {
            TextField("Remote host", text:$initial.address)
            TextField("Remote port", text:$initial.remote)
            TextField("Local port (automatic)", text:$initial.local)
            Toggle("Save service", isOn:$initial.save)
            if initial.save {
                TextField("Service name", text:$initial.name)
                Toggle("Restore on connect", isOn:$initial.restore)
            }
            if !error.isEmpty { Text(error).textSelection(.enabled) }
            HStack {
                Button("Cancel",action:close)
                Spacer()
                if initial.save { Button("Save") { apply(start:false) } }
                Button("Forward") { apply(start:true) }.keyboardShortcut(.defaultAction)
            }.disabled(busy)
        }.frame(width:380).padding(18)
    }
}
