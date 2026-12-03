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
        return ["id": id, "name": name.isEmpty ? String(r) : name, "remotehost": address.isEmpty ? "127.0.0.1" : address,
                "remoteport": r, "localport": l, "restore": restore]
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
                ports[id] = HostPort(id: id, port: port, owner: owner, addresses: [])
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
    var generation = UUID()
    @State private var listeners = [HostPort]()
    @State private var partial = false
    @State private var tunnels = [ToolData]()
    @State private var saved = [ToolData]()
    @State private var filter = ""
    @State private var error = ""
    @State private var refresh = UUID()
    @State private var pending = false
    @State private var loading = true
    @State private var pendingKey: String?
    @State private var hoveredPort: String?
    @State private var copiedTunnel: String?

    private func reload() async throws {
        if host != "local" {
            tunnels = try await ctx.client.rpc("portforwardlist", ["connname": host]) as? [ToolData] ?? []
        }
        let response = try await ctx.client.rpc("remotelisteningports", NSNull(), route: "conn:" + host, timeoutMS: 8000) as? ToolData
        partial = response?["partial"] as? Bool == true
        listeners = HostPort.rows(response?["ports"] as? [ToolData] ?? [])
    }

    private func editor(_ initial: ForwardDefinition) {
        ToolPanels.shared.show(initial.save ? "Saved Service" : "Forward Port",
                               size: NSSize(width: 400, height: 420),
                               fitContent: true,
                               in: ctx.anchor) { close in
            ForwardEditor(ctx: ctx, host: host, initial: initial) {
                close()
                refresh = UUID()
            }
        }
    }

    private func change(_ method: String, _ payload: ToolData, key: String) {
        guard !pending else { return }
        pending = true
        pendingKey = key
        Task {
            defer { pending = false; pendingKey = nil }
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
        ctx.open(["view": "web", "url": "http://\(host):\(port)"])
    }

    private func endpoint(_ item: ToolData) -> String {
        let host = item["remotehost"] as? String ?? "127.0.0.1"
        return "\(host.contains(":") ? "[\(host)]" : host):\(item["remoteport"] as? Int ?? 0)"
    }

    private func sectionHeader(_ text: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(nsColor: Chrome.secondary))
            Text(String(count))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundColor(Color(nsColor: Chrome.secondary))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: Chrome.control)))
            Spacer()
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func activeCard(_ row: ToolData) -> some View {
        let id = row["id"] as? String ?? ""
        let local = row["localport"] as? Int ?? 0
        let status = row["status"] as? String ?? ""
        let isActive = status == "active" && local > 0
        let message = row["error"] as? String ?? ""
        let isCopied = copiedTunnel == id && !id.isEmpty
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(isActive ? Color.green : .orange).frame(width: 7, height: 7)
                    Text((local > 0 ? String(local) : "—") + " → " + endpoint(row))
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(nsColor: Chrome.text))
                        .truncationMode(.middle)
                        .lineLimit(1)
                        .help(endpoint(row))
                }
                Text(message.isEmpty ? status.capitalized : message)
                    .font(.system(size: 11))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                    .lineLimit(1)
                    .help(message)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                GTIconButton(symbol: "arrow.up.forward.square", label: "Open in Browser") { browse(local) }
                    .disabled(!isActive)
                GTIconButton(symbol: isCopied ? "checkmark" : "doc.on.doc",
                             label: isCopied ? "Copied" : "Copy address",
                             tint: isCopied ? .green : nil) {
                    copyToolText("http://127.0.0.1:\(local)")
                    copiedTunnel = id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedTunnel == id { copiedTunnel = nil }
                    }
                }
                .disabled(!isActive)
                GTIconButton(symbol: "bookmark", label: "Save service") {
                    var definition = ForwardDefinition(port: row["remoteport"] as? Int ?? 0)
                    definition.local = local > 0 ? String(local) : ""
                    definition.address = row["remotehost"] as? String ?? "127.0.0.1"
                    definition.save = true
                    editor(definition)
                }
                if pendingKey == "tunnel:" + id {
                    GTSpinner(size: 13)
                        .padding(.horizontal, 6)
                } else {
                    GTIconButton(symbol: "stop.circle", label: "Stop forwarding") {
                        change("portforwardstop", ["id": id], key: "tunnel:" + id)
                    }
                    .disabled(pending)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Chrome.raised)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color(nsColor: pendingKey == "tunnel:" + id ? Chrome.accent : Chrome.line), lineWidth: 1))
        .opacity(pending && pendingKey != "tunnel:" + id ? 0.55 : 1)
    }

    private func serviceCard(_ row: ToolData) -> some View {
        let key = "service:" + (row["id"] as? String ?? endpoint(row))
        let busyRow = pendingKey == key
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row["name"] as? String ?? endpoint(row))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(nsColor: Chrome.text))
                Text(endpoint(row))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            if busyRow {
                GTSpinner(size: 13)
                    .padding(.horizontal, 6)
            } else {
                HStack(spacing: 2) {
                    GTIconButton(symbol: "play.fill", label: "Start service") {
                        change("portforwardstart", row.merging(["connname": host]) { _, b in b }, key: key)
                    }
                    GTIconButton(symbol: "pencil", label: "Edit service") {
                        editor(ForwardDefinition(saved: row))
                    }
                    GTIconButton(symbol: "trash", label: "Forget service") {
                        if confirmAction("Forget saved service?", endpoint(row)) {
                            change("updatesavedportservice", ["host": host, "service": row, "remove": true], key: key)
                        }
                    }
                }
                .disabled(pending)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Chrome.raised)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color(nsColor: busyRow ? Chrome.accent : Chrome.line), lineWidth: 1))
        .opacity(pending && !busyRow ? 0.55 : 1)
    }

    private func listenerRow(_ row: HostPort, isLast: Bool) -> some View {
        let hot = hoveredPort == row.id
        return HStack(spacing: 10) {
            Text(String(row.port))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(nsColor: Chrome.text))
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if !row.owner.isEmpty {
                    Text(row.owner)
                        .font(.system(size: 12))
                        .foregroundColor(Color(nsColor: Chrome.text))
                        .help(row.owner)
                }
                Text(row.scope)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                    .help(row.addresses.joined(separator: ", "))
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            if host == "local" {
                GTIconButton(symbol: "arrow.up.forward.square", label: "Open in Browser") {
                    browse(row.port, address: row.address)
                }
            } else {
                Button("Forward") {
                    var definition = ForwardDefinition(port: row.port)
                    definition.address = row.address
                    editor(definition)
                }
                .buttonStyle(GTButtonStyle(role: hot ? .secondary : .ghost, compact: true))
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(hot ? Color(nsColor: Chrome.hover).opacity(0.65) : .clear)
        .overlay(alignment: .bottom) {
            if !isLast {
                Color(nsColor: Chrome.subtleLine).frame(height: 1).padding(.horizontal, 10)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredPort = row.id } else if hoveredPort == row.id { hoveredPort = nil }
        }
    }

    var body: some View {
        let matches = listeners.filter {
            filter.isEmpty || String($0.port).contains(filter)
                || $0.owner.localizedCaseInsensitiveContains(filter)
                || $0.scope.localizedCaseInsensitiveContains(filter)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                GTSearchField("Filter listening ports", text: $filter) {
                    if pending || loading {
                        GTSpinner(size: 12)
                    } else {
                        Text(String(matches.count))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                    }
                }
                GTIconButton(symbol: "arrow.clockwise", label: "Refresh ports", size: 28, symbolSize: 12) {
                    error = ""
                    refresh = UUID()
                }
                if host != "local" {
                    Button("Forward…") { editor(ForwardDefinition()) }
                        .buttonStyle(.gtSecondary)
                }
            }

            if !error.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.system(size: 12))
                        .lineLimit(3)
                        .help(error)
                        .foregroundColor(.orange)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Retry") { error = ""; refresh = UUID() }
                        .buttonStyle(.gtSecondaryCompact)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !tunnels.isEmpty {
                        sectionHeader("Active Forwards", count: tunnels.count)
                        ForEach(Array(tunnels.enumerated()), id: \.offset) { _, row in activeCard(row) }
                    }
                    if !saved.isEmpty {
                        sectionHeader("Saved Services", count: saved.count)
                        ForEach(Array(saved.enumerated()), id: \.offset) { _, row in serviceCard(row) }
                    }
                    sectionHeader("Listening Ports", count: matches.count)
                    if partial {
                        Text("Some process names are unavailable.")
                            .font(.system(size: 11))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                    }
                    if loading && listeners.isEmpty {
                        GTSkeletonList(rows: 5, rowHeight: 40)
                    } else if matches.isEmpty && error.isEmpty {
                        Text(filter.isEmpty ? "No listening ports" : "No matching ports")
                            .font(.system(size: 12.5))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                            .padding(.vertical, 14)
                    } else if !matches.isEmpty {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, row in
                                listenerRow(row, isLast: index == matches.count - 1)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Chrome.raised)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .task(id: "\(refresh.uuidString)-\(generation.uuidString)") {
            loading = true
            error = ""
            if host != "local" {
                if let config = try? await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData {
                    let conn = (config["connections"] as? ToolData)?[host] as? ToolData
                    saved = conn?["conn:services"] as? [ToolData] ?? []
                }
            }
            while !Task.isCancelled {
                do {
                    try await reload()
                    error = ""
                    loading = false
                } catch {
                    if !Task.isCancelled {
                        loading = false
                        self.error = "Couldn’t refresh ports. " + error.localizedDescription
                    }
                }
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }
}

@MainActor
struct ForwardEditor: View {
    let ctx: ToolContext
    let host: String
    @State var initial: ForwardDefinition
    let close: () -> Void
    @State private var error = ""
    @State private var request: Task<Void, Never>?
    @FocusState private var focusField: Field?
    private enum Field { case remote, local }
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
                    _ = try await ctx.client.rpc("updatesavedportservice", ["host": host, "service": service])
                    saved = true
                }
                if start {
                    service["connname"] = host
                    let tunnel = try await ctx.client.rpc("portforwardstart", service) as? ToolData
                    if open, let port = tunnel?["localport"] as? Int, (1...65535).contains(port) {
                        ctx.open(["view": "web", "url": "http://127.0.0.1:\(port)"])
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

    private func labeledField(_ label: String, text: Binding<String>, hint: String, monospaced: Bool = true, field: Field? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(Color(nsColor: Chrome.secondary))
            TextField(hint, text: text)
                .textFieldStyle(.plain)
                .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
                .focused($focusField, equals: field)
                .onSubmit { apply(start: true) }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: Chrome.control)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: focusField == field && field != nil ? Chrome.accent : Chrome.line), lineWidth: 1))
                .accessibilityLabel(label)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: "server.rack")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color(nsColor: Chrome.accent))
                Text(host)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(nsColor: Chrome.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Chrome.panel)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: Chrome.subtleLine), lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                labeledField("Remote host", text: $initial.address, hint: "127.0.0.1")
                HStack(spacing: 10) {
                    labeledField("Remote port", text: $initial.remote, hint: "Required", field: .remote)
                    labeledField("Local port", text: $initial.local, hint: "Automatic", field: .local)
                }
                Toggle("Save service", isOn: $initial.save)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12.5))
                    .padding(.top, 2)
                if initial.save {
                    labeledField("Service name", text: $initial.name, hint: "Optional", monospaced: false)
                    Toggle("Restore on connect", isOn: $initial.restore)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                }
            }
            .disabled(busy)

            if !error.isEmpty {
                Text(error)
                    .font(.system(size: 12))
                    .lineLimit(3)
                    .help(error)
                    .foregroundColor(.orange)
                    .textSelection(.enabled)
            }

            if busy {
                GTProgressBar()
            } else {
                Color(nsColor: Chrome.subtleLine).frame(height: 1)
            }

            HStack(spacing: 8) {
                Button("Cancel") { request?.cancel(); close() }
                    .buttonStyle(.gtSecondary)
                Spacer(minLength: 4)
                if busy {
                    HStack(spacing: 7) {
                        GTSpinner(size: 12)
                        Text(initial.save && initial.remote.isEmpty ? "Saving…" : "Forwarding…")
                            .font(.system(size: 12))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                    }
                } else {
                    if initial.save {
                        Button("Save") { apply(start: false) }
                            .buttonStyle(.gtSecondary)
                    }
                    Button("Forward & Open") { apply(start: true, open: true) }
                        .buttonStyle(.gtSecondary)
                    Button("Forward") { apply(start: true) }
                        .buttonStyle(.gtPrimary)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .onAppear {
            focusField = initial.remote.isEmpty ? .remote : .local
            DispatchQueue.main.async { ToolPanels.shared.relayout(in: ctx.anchor?.window) }
        }
        .onChange(of: initial.save) { _ in
            DispatchQueue.main.async { ToolPanels.shared.relayout(in: ctx.anchor?.window) }
        }
        .onChange(of: error) { _ in
            DispatchQueue.main.async { ToolPanels.shared.relayout(in: ctx.anchor?.window) }
        }
        .onDisappear { request?.cancel() }
    }
}
