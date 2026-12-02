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
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = local.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.contains("/"), !address.contains(where: \.isWhitespace) else {
            throw WaveError("Enter a hostname or IP address without a scheme, path or spaces.")
        }
        guard let r = Int(remote), (1...65535).contains(r) else {
            throw WaveError("Enter a remote port from 1 to 65535.")
        }
        guard let l = Int(local.isEmpty ? "0" : local), (0...65535).contains(l) else {
            throw WaveError("Enter a local port from 1 to 65535, or leave it blank for automatic assignment.")
        }
        return ["id":id, "name":name.isEmpty ? String(r) : name, "remotehost":address.isEmpty ? "127.0.0.1" : address,
                "remoteport":r, "localport":l, "restore":restore]
    }
}

struct HostPort: Identifiable {
    let id: String
    let port: Int
    let owner: String
    var addresses: [String]
    var scope: String {
        if addresses.contains(where: { ["0.0.0.0", "::", "*", ""].contains($0) }) { return "All interfaces" }
        return addresses.joined(separator: ", ")
    }
    var address: String {
        if addresses.contains(where: { ["0.0.0.0", "*", "", "127.0.0.1"].contains($0) }) { return "127.0.0.1" }
        if addresses.contains("::") { return "::1" }
        return addresses.first ?? "127.0.0.1"
    }
    static func rows(_ listeners: [ToolData]) -> [HostPort] {
        var ports = [String: HostPort]()
        for listener in listeners {
            guard let port = listener["port"] as? Int, (1...65535).contains(port) else { continue }
            let pid = listener["pid"] as? Int ?? 0
            let id = "\(port):\(pid)"
            let address = listener["address"] as? String ?? ""
            if ports[id] == nil {
                let owner = [listener["command"] as? String, pid == 0 ? nil : "PID \(pid)", listener["user"] as? String]
                    .compactMap { $0 }.joined(separator: " · ")
                ports[id] = HostPort(id:id, port:port, owner:owner, addresses:[])
            }
            if ports[id]?.addresses.contains(address) == false { ports[id]?.addresses.append(address) }
        }
        return ports.values.sorted { $0.port == $1.port ? $0.id < $1.id : $0.port < $1.port }
    }
}

@MainActor
struct PortsPane: View {
    let ctx: ToolContext
    let host: String
    @State private var listeners = [HostPort]()
    @State private var partial = false
    @State private var tunnels = [ToolData]()
    @State private var saved = [ToolData]()
    @State private var filter = ""
    @State private var error = ""
    @State private var refresh = UUID()
    @State private var pending = false
    @State private var loading = true

    private func reload() async throws {
        if host != "local" {
            tunnels = try await ctx.client.rpc("portforwardlist", ["connname":host]) as? [ToolData] ?? []
        }
        let response = try await ctx.client.rpc("remotelisteningports", NSNull(), route:"conn:" + host, timeoutMS:8000) as? ToolData
        partial = response?["partial"] as? Bool == true
        listeners = HostPort.rows(response?["ports"] as? [ToolData] ?? [])
    }

    private func editor(_ initial: ForwardDefinition) {
        ToolPanels.shared.show(initial.save ? "Saved Service" : "Forward Port", size:NSSize(width:420,height:400), in:ctx.anchor) { close in
            ForwardEditor(ctx:ctx, host:host, initial:initial) { close(); refresh = UUID() }
        }
    }

    private func change(_ method: String, _ payload: ToolData) {
        guard !pending else { return }
        pending = true
        Task {
            defer { pending = false }
            do {
                _ = try await ctx.client.rpc(method, payload)
                error = ""
                refresh = UUID()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func browse(_ port: Int, address: String = "127.0.0.1") {
        guard (1...65535).contains(port) else { return }
        let host = address.contains(":") ? "[\(address)]" : address
        ctx.open(["view":"web", "url":"http://\(host):\(port)"])
    }

    private func endpoint(_ item: ToolData) -> String {
        let host = item["remotehost"] as? String ?? "127.0.0.1"
        return "\(host.contains(":") ? "[\(host)]" : host):\(item["remoteport"] as? Int ?? 0)"
    }

    private func icon(_ symbol: String, _ text: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName:symbol).font(.system(size:12, weight:.medium))
                .frame(width:23,height:25).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundColor(Color(nsColor:Chrome.secondary))
            .help(text).accessibilityLabel(text)
    }
    private func title(_ text: String, count: Int) -> some View {
        HStack {
            Text(text).fontWeight(.semibold)
            Text(String(count)).foregroundStyle(.secondary)
            Spacer()
        }.font(.system(size:12)).padding(.top,6)
    }
    private func active(_ row: ToolData) -> some View {
        let local = row["localport"] as? Int ?? 0
        let status = row["status"] as? String ?? ""
        let message = row["error"] as? String ?? ""
        return VStack(alignment:.leading, spacing:3) {
            HStack(spacing:5) {
                Circle().fill(status == "active" ? Color.green : .orange).frame(width:6,height:6)
                Text(String(local) + " → " + endpoint(row)).font(.system(size:12,weight:.medium,design:.monospaced))
                    .truncationMode(.middle).lineLimit(1).help(endpoint(row))
            }
            HStack(spacing:3) {
                Text(message.isEmpty ? status.capitalized : message).foregroundStyle(.secondary)
                    .lineLimit(1).help(message).font(.caption)
                Spacer(minLength:2)
                icon("arrow.up.forward.square","Open") { browse(local) }.disabled(status != "active")
                icon("doc.on.doc","Copy address") { copyToolText("http://127.0.0.1:\(local)") }
                icon("bookmark","Save service") {
                    var definition = ForwardDefinition(port:row["remoteport"] as? Int ?? 0)
                    definition.local = String(local)
                    definition.address = row["remotehost"] as? String ?? "127.0.0.1"
                    definition.save = true
                    editor(definition)
                }
                icon("stop.circle","Stop forwarding") { change("portforwardstop", ["id":row["id"] ?? ""]) }
            }
        }.padding(9).background(RoundedRectangle(cornerRadius:7).fill(Color(nsColor:Chrome.raised)))
    }
    private func service(_ row: ToolData) -> some View {
        HStack(spacing:3) {
            VStack(alignment:.leading, spacing:2) {
                Text(row["name"] as? String ?? endpoint(row)).font(.body.weight(.medium))
                Text(endpoint(row)).foregroundStyle(.secondary).font(.caption)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength:2)
            icon("play.fill","Start service") { change("portforwardstart", row.merging(["connname":host]) { _,b in b }) }
            icon("pencil","Edit service") { editor(ForwardDefinition(saved:row)) }
            icon("trash","Forget service") {
                if confirmAction("Forget saved service?", endpoint(row)) {
                    change("updatesavedportservice", ["host":host,"service":row,"remove":true])
                }
            }
        }.padding(9).background(RoundedRectangle(cornerRadius:7).fill(Color(nsColor:Chrome.raised)))
    }
    private func listener(_ row: HostPort) -> some View {
        HStack(spacing:8) {
            Text(String(row.port)).font(.system(size:12, weight:.medium, design:.monospaced)).frame(width:41, alignment:.leading)
            VStack(alignment:.leading, spacing:2) {
                if !row.owner.isEmpty { Text(row.owner).help(row.owner).font(.system(size:12)) }
                Text(row.scope).font(.caption).foregroundStyle(.secondary).help(row.addresses.joined(separator:", "))
            }.lineLimit(1)
            Spacer(minLength:2)
            if host == "local" {
                icon("arrow.up.forward.square","Open") { browse(row.port,address:row.address) }
            } else {
                Button("Forward") {
                    var definition = ForwardDefinition(port:row.port)
                    definition.address = row.address
                    editor(definition)
                }.buttonStyle(.link).controlSize(.small)
            }
        }.padding(.horizontal,6).frame(minHeight:34)
        .overlay(alignment:.bottom) { Color(nsColor:Chrome.line).frame(height:1) }
    }
    var body: some View {
        let matches = listeners.filter { filter.isEmpty || String($0.port).contains(filter)
            || $0.owner.localizedCaseInsensitiveContains(filter) || $0.scope.localizedCaseInsensitiveContains(filter) }
        VStack(alignment: .leading, spacing:8) {
            HStack(spacing:6) {
                TextField("Filter listening ports", text:$filter).textFieldStyle(.roundedBorder)
                if !filter.isEmpty { icon("xmark.circle.fill","Clear filter") { filter = "" } }
                icon("arrow.clockwise","Refresh ports") { error = ""; refresh = UUID() }
                if host != "local" { Button("Forward…") { editor(ForwardDefinition()) }.controlSize(.small) }
            }
            if !error.isEmpty {
                HStack {
                    Text(error).lineLimit(3).help(error).foregroundStyle(.orange).textSelection(.enabled)
                    Spacer()
                    Button("Refresh") { refresh = UUID() }.controlSize(.small)
                }
            }
            ScrollView {
                LazyVStack(alignment:.leading, spacing:5) {
                    if !tunnels.isEmpty {
                        title("Active forwards", count:tunnels.count)
                        ForEach(Array(tunnels.enumerated()), id:\.offset) { _, row in active(row) }
                    }
                    if !saved.isEmpty {
                        title("Saved services", count:saved.count)
                        ForEach(Array(saved.enumerated()), id:\.offset) { _, row in service(row) }
                    }
                    title("Listening ports", count:matches.count)
                    if loading { ProgressView().controlSize(.small) }
                    else if matches.isEmpty && error.isEmpty {
                        Text(filter.isEmpty ? "No listening ports" : "No matching ports")
                            .foregroundStyle(.secondary).padding(.vertical,6)
                    }
                    if partial { Text("Some process names are unavailable.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(matches) { listener($0) }
                }.disabled(pending)
            }
        }.task(id: refresh) {
            loading = true
            error = ""
            do {
                if host != "local" {
                    let config = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
                    let conn = (config?["connections"] as? ToolData)?[host] as? ToolData
                    saved = conn?["conn:services"] as? [ToolData] ?? []
                }
                while !Task.isCancelled {
                    try await reload()
                    loading = false
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                }
            } catch {
                if !Task.isCancelled {
                    loading = false
                    self.error = "Couldn’t refresh ports. " + error.localizedDescription
                }
            }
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
    @State private var request: Task<Void,Never>?
    private var busy: Bool { request != nil }
    private func apply(start: Bool, open: Bool = false) {
        guard !busy else { return }
        error = ""
        request = Task {
            defer { request = nil }
            var saved = false
            do {
                var service = try initial.fields()
                if initial.save {
                    _ = try await ctx.client.rpc("updatesavedportservice", ["host":host,"service":service])
                    saved = true
                }
                if start {
                    service["connname"] = host
                    let tunnel = try await ctx.client.rpc("portforwardstart", service) as? ToolData
                    if open, let port = tunnel?["localport"] as? Int, (1...65535).contains(port) {
                        ctx.open(["view":"web","url":"http://127.0.0.1:\(port)"])
                    }
                }
                close()
            } catch {
                if !Task.isCancelled {
                    self.error = (saved ? "Service saved. Couldn’t forward the port. " : "") + error.localizedDescription
                }
            }
        }
    }
    private func field(_ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(hint, text: text).textFieldStyle(.roundedBorder).accessibilityLabel(label)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing:10) {
            Label(host, systemImage:"server.rack").lineLimit(1).truncationMode(.middle).font(.body.weight(.medium))
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    field("Remote host", text: $initial.address, hint: "127.0.0.1")
                    HStack(spacing: 9) {
                        field("Remote port", text: $initial.remote, hint: "Required")
                        field("Local port", text: $initial.local, hint: "Automatic")
                    }
                    Toggle("Save service", isOn: $initial.save)
                    if initial.save {
                        field("Service name", text: $initial.name, hint: "Optional")
                        Toggle("Restore on connect", isOn: $initial.restore)
                    }
                }.disabled(busy).padding(4)
            }
            if !error.isEmpty { Text(error).lineLimit(3).help(error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { request?.cancel(); close() }
                Spacer(minLength:2)
                if busy { ProgressView().controlSize(.small) }
                else {
                    if initial.save { Button("Save") { apply(start:false) } }
                    Button("Forward") { apply(start:true) }.keyboardShortcut(.defaultAction)
                    Button("Forward & Open") { apply(start:true, open:true) }
                }
            }
        }.controlSize(.small).onDisappear { request?.cancel() }
    }
}
