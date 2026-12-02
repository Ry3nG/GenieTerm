// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

private func sizeLabel(_ value: Any?) -> String {
    guard let n = value as? NSNumber, n.doubleValue >= 0 else { return "—" }
    return ByteCountFormatter.string(fromByteCount: n.int64Value, countStyle: .memory)
}

private func metric(_ value: Any?, _ units: String = "%") -> String {
    guard let n = value as? NSNumber, n.doubleValue >= 0 else { return "—" }
    return String(format: "%.1f", n.doubleValue) + units
}

@MainActor
struct HostPane: View {
    let ctx: ToolContext
    @State private var section = "Overview"
    @State private var generation = UUID()
    @State private var connectionError = ""
    @State private var connected = false
    @State private var saveSection: Task<Void, Never>?

    init(ctx: ToolContext) {
        self.ctx = ctx
        let saved = (ctx.meta["host:tab"] as? String)?.capitalized ?? ""
        let fallback = ctx.meta["view"] as? String == "processviewer" ? "Processes" : "Overview"
        _section = State(initialValue: ["Overview", "Processes", "Ports", "Sessions"].contains(saved) ? saved : fallback)
    }

    private var host: String { ctx.host.isEmpty ? "local" : ctx.host }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(host).font(.headline).lineLimit(1)
                Picker("", selection: $section) {
                    ForEach(["Overview", "Processes", "Ports", "Sessions"], id: \.self) { Text($0) }
                }.labelsHidden().frame(maxWidth: 160)
                Spacer()
                Menu("Open") {
                    Button("Terminal") { ctx.openView("term") }
                    Button("Files") { ctx.openView("preview") }
                    Button("SSH Connections…") { ctx.show("ssh") }
                    Button("Refresh Connection") { generation = UUID() }
                }.fixedSize()
            }
            if section == "Sessions" { Sessions(ctx: ctx, close: {}, all: false) }
            else if !connectionError.isEmpty {
                Text(connectionError).textSelection(.enabled)
                Button("Retry") { generation = UUID() }
            } else if !connected { ProgressView() }
            else if section == "Processes" { ProcessPane(ctx: ctx, host: host) }
            else if section == "Ports" { PortsPane(ctx: ctx, host: host) }
            else { OverviewPane(ctx: ctx, host: host) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: section) { value in
            let previous = saveSection
            saveSection = Task {
                await previous?.value
                _ = try? await ctx.client.service("object", "UpdateObjectMeta",
                                                   ["block:" + ctx.blockID, ["host:tab": value.lowercased()]])
            }
        }
        .task(id: generation) {
            connectionError = ""
            connected = false
            do {
                if host != "local" { _ = try await ctx.client.rpc("connensure", ["connname":host, "logblockid":ctx.blockID]) }
                connected = true
            } catch { if !Task.isCancelled { connectionError = error.localizedDescription } }
        }
    }
}

@MainActor
private struct OverviewPane: View {
    let ctx: ToolContext
    let host: String
    @State private var info: ToolData = [:]
    @State private var latest: ToolData = [:]
    @State private var samples = [Double]()
    @State private var error = ""
    private var values: ToolData { latest["values"] as? ToolData ?? [:] }
    private var route: String { "conn:" + host }

    private func received(_ event: ToolData) {
        guard let data = event["data"] as? ToolData,
              (data["ts"] as? Int64 ?? 0) > (latest["ts"] as? Int64 ?? 0) else { return }
        latest = data
        if let cpu = values["cpu"] as? Double {
            samples.append(cpu)
            if samples.count > 90 { samples.removeFirst() }
        }
    }

    @ViewBuilder private var performance: some View {
        Text("CPU   " + metric(values["cpu"])).font(.headline)
        GeometryReader { geometry in
            Path { path in
                for (i, sample) in samples.enumerated() {
                    let point = CGPoint(x: geometry.size.width * CGFloat(i) / CGFloat(max(1, samples.count-1)),
                        y: geometry.size.height * CGFloat(1 - min(100, max(0, sample)) / 100))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }.stroke(Color.accentColor, lineWidth: 2)
        }.frame(height: 54)
        Text("Memory   " + metric(values["mem:used"], " GB") + " / " + metric(values["mem:total"], " GB"))
        Text("Swap   " + metric(values["swap:used"], " GB") + "   Load   " + metric(values["load:1"], ""))
        Text("Network   ↓ " + sizeLabel(values["net:down"]) + "/s    ↑ " + sizeLabel(values["net:up"]) + "/s")
        ForEach(Array((latest["disks"] as? [ToolData] ?? []).enumerated()), id: \.offset) { _, disk in
            Text((disk["mount"] as? String ?? "") + "   " + metric(disk["percent"]) + " used")
        }
        ForEach(Array((latest["gpus"] as? [ToolData] ?? []).enumerated()), id: \.offset) { _, gpu in
            DisclosureGroup((gpu["name"] as? String ?? "GPU") + "  " + metric(gpu["util"])) {
                Text(sizeLabel(gpu["memused"]) + " / " + sizeLabel(gpu["memtotal"]) + "   " + metric(gpu["temp"], " °C") + "   " + metric(gpu["power"], " W"))
                ForEach(Array((gpu["processes"] as? [ToolData] ?? []).enumerated()), id: \.offset) { _, process in
                    Text("\(process["pid"] as? Int ?? 0)  \(process["command"] as? String ?? "")  \(sizeLabel(process["memused"]))")
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(info["hostname"] as? String ?? host).font(.title2)
                Text(["os","arch","cpumodel","gpudriver","cudaversion"].compactMap { info[$0] as? String }.joined(separator: "  ·  "))
                if !error.isEmpty { Text(error) }
                performance
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }.task {
            let watcher = UUID().uuidString
            let sub = ctx.client.observe("sysinfo", scope: host, received)
            defer {
                ctx.client.removeObserver(sub)
                Task { _ = try? await ctx.client.rpc("remotesysinfowatch", ["watcherid":watcher, "active":false], route:route) }
            }
            do {
                info = try await ctx.client.rpc("remotehostinfo", NSNull(), route: route, timeoutMS: 9000) as? ToolData ?? [:]
                let previous = try? await ctx.client.rpc("eventreadhistory", ["event":"sysinfo","scope":host,"maxitems":90])
                (previous as? [ToolData])?.forEach(received)
                while !Task.isCancelled {
                    _ = try await ctx.client.rpc("remotesysinfowatch", ["watcherid":watcher,"active":true], route:route)
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

@MainActor
private struct ProcessPane: View {
    let ctx: ToolContext
    let host: String
    @State private var query = ""
    @State private var sort = "cpu"
    @State private var descending = true
    @State private var rows = [ToolData]()
    @State private var error = ""
    @State private var limit = 100
    @State private var total = 0
    private var route: String { "conn:" + host }

    private func signal(_ item: ToolData, name: String) {
        guard let pid = item["pid"] as? Int, pid > 1,
              confirmAction("Send \(name) to process \(pid)?", item["command"] as? String ?? "") else { return }
        Task {
            do { _ = try await ctx.client.rpc("remoteprocesssignal", ["pid":pid,"signal":name], route:route) }
            catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack {
            HStack {
                TextField("Search processes", text: $query)
                Picker("", selection: $sort) {
                    Text("CPU").tag("cpu"); Text("Memory").tag("mem"); Text("PID").tag("pid"); Text("Command").tag("command")
                }.frame(width: 110)
                Button(descending ? "↓" : "↑") { descending.toggle() }
            }
            if !error.isEmpty { Text(error).textSelection(.enabled) }
            List(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(String(row["pid"] as? Int ?? 0)).foregroundStyle(.secondary)
                    Text(row["command"] as? String ?? "").lineLimit(1).help(row["command"] as? String ?? "")
                    Spacer()
                    Text(metric(row["cpu"]))
                    Text(sizeLabel(row["mem"]))
                }.monospacedDigit().contextMenu {
                    Button("Copy Command") { copyToolText(row["command"] as? String ?? "") }
                    ForEach(["SIGTERM","SIGINT","SIGHUP","SIGKILL"], id: \.self) { name in
                        Button(name + "…") { signal(row, name: name) }
                    }
                }
            }
            if total > limit { Button("Show More (\(total) matches)") { limit += 100 } }
        }.task(id: "\(sort),\(descending),\(limit),\(query)") {
            let widget = UUID().uuidString
            defer { Task { _ = try? await ctx.client.rpc("remoteprocesslist", ["widgetid":widget,"release":true], route:route) } }
            do {
                if !query.isEmpty { try await Task.sleep(nanoseconds: 200_000_000) }
                while !Task.isCancelled {
                    let result = try await ctx.client.rpc("remoteprocesslist",
                        ["widgetid":widget, "interval":2000, "limit":limit, "textsearch":query,
                         "sortby":sort, "sortdesc":descending], route:route, timeoutMS:8000) as? ToolData
                    try Task.checkCancellation()
                    rows = result?["processes"] as? [ToolData] ?? []
                    total = result?["filteredcount"] as? Int ?? rows.count
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
