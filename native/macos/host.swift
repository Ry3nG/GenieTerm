// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

private let gib = 1_073_741_824.0

private func number(_ value: Any?) -> Double? {
    guard let n = (value as? NSNumber)?.doubleValue, n.isFinite, n >= 0 else { return nil }
    return n
}

private func metric(_ value: Any?, _ units: String = "%", decimals: Int = 0) -> String {
    guard let n = number(value) else { return "—" }
    return String(format: "%.*f", decimals, n) + units
}

private func capacity(_ used: Any?, _ total: Any? = nil, bytes: Bool = false) -> String {
    guard let used = number(used) else { return "—" }
    let total = number(total)
    let largest = (total ?? used) / (bytes ? gib : 1)
    let unit = largest >= 1024 ? "TB" : largest > 0 && largest < 0.1 ? "MB" : "GB"
    let divisor = (bytes ? gib : 1) * (unit == "TB" ? 1024 : unit == "MB" ? 1 / 1024 : 1)
    func amount(_ n: Double) -> String {
        metric(n / divisor, "", decimals: n / divisor >= 100 ? 0 : 1)
    }
    return amount(used) + (total.map { "/" + amount($0) } ?? "") + " " + unit
}

private func rate(_ value: Any?) -> String {
    guard let n = number(value) else { return "—" }
    if n < 1000 { return metric(n, " B/s") }
    if n < 1e6 { return metric(n / 1e3, " KB/s", decimals: 1) }
    if n < 1e9 { return metric(n / 1e6, " MB/s", decimals: 1) }
    return metric(n / 1e9, " GB/s", decimals: 2)
}

private func percent(_ used: Any?, _ total: Any?) -> Double? {
    guard let used = number(used), let total = number(total), total > 0 else { return nil }
    return min(100, 100 * used / total)
}

@MainActor
struct HostPane: View {
    let ctx: ToolContext
    private let live: Bool
    private static let sections = ["Overview", "Processes", "Ports", "Sessions"]
    @State private var section: String
    @State private var expandedActions = false
    @State private var generation = UUID()
    @State private var connectionError = ""
    @State private var connected = false
    @State private var saveSection: Task<Void, Never>?
    @State private var info: ToolData
    @State private var telemetry: Telemetry

    init(ctx: ToolContext, info: ToolData = [:], samples: [ToolData]? = nil) {
        self.ctx = ctx
        live = samples == nil
        let saved = (ctx.meta["host:tab"] as? String)?.capitalized ?? ""
        let fallback = ctx.meta["view"] as? String == "processviewer" ? "Processes" : "Overview"
        _section = State(initialValue: Self.sections.contains(saved) ? saved : fallback)
        _info = State(initialValue: info)
        var data = Telemetry()
        for sample in samples ?? [] { data.record(sample) }
        _telemetry = State(initialValue: data)
    }

    private var host: String { ctx.host.isEmpty ? "local" : ctx.host }
    private var route: String { "conn:" + host }
    private var subtitle: String {
        var parts: [String] = []
        if let os = info["os"] as? String, !os.isEmpty { parts.append(os) }
        if let cores = info["numcpu"] as? Int, cores > 0 { parts.append(cores == 1 ? "1 core" : "\(cores) cores") }
        if let memory = number(info["memtotal"]), memory > 0 {
            parts.append(capacity(memory, bytes: true).replacingOccurrences(of: ".0 GB", with: " GB"))
        }
        if let boot = number(info["boottime"]), boot > 0 {
            let minutes = Int(max(0, Date().timeIntervalSince1970 - boot) / 60)
            if minutes >= 1440 { parts.append(minutes < 2880 ? "up 1 day" : "up \(minutes / 1440) days") }
            else if minutes >= 60 { parts.append("up \(minutes / 60) h \(minutes % 60) min") }
            else { parts.append("up \(minutes) min") }
        }
        return parts.joined(separator: " · ")
    }

    private func identity(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Text(info["hostname"] as? String ?? host.components(separatedBy: "@").last ?? host)
                    .font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(host == "local" ? "LOCAL" : "SSH")
                    .font(.system(size: 9, weight: .semibold)).tracking(0.6)
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(Color(nsColor: Chrome.line)))
                if compact { Spacer(); actions }
            }
            if !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 11)).foregroundColor(Color(nsColor: Chrome.secondary))
                    .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.92).help(subtitle)
            }
        }
        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        .help([info["arch"] as? String, info["kernel"] as? String].compactMap { $0 }.joined(separator: " · "))
    }

    private var actions: some View {
        Button { expandedActions.toggle() } label: {
            Image(systemName: expandedActions ? "xmark" : "ellipsis").frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: expandedActions ? Chrome.hover : Chrome.raised)))
        }.buttonStyle(.plain).help("Host actions").accessibilityLabel("Host actions")
    }

    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button {
            expandedActions = false
            run()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: Chrome.raised)))
        }.buttonStyle(.plain)
    }

    private func navigation(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Self.sections, id: \.self) { name in
                Button { section = name; expandedActions = false } label: {
                    Group {
                        if compact {
                            let icon = ["Overview":"gauge", "Processes":"list.bullet", "Ports":"arrow.left.arrow.right"]
                            Image(systemName: icon[name] ?? "terminal").font(.system(size: 13, weight: .medium))
                        } else {
                            Text(name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                        .foregroundColor(Color(nsColor: section == name ? Chrome.text : Chrome.secondary))
                        .padding(.horizontal, 3).frame(maxWidth: .infinity, minHeight: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(section == name ? Color(nsColor: Chrome.hover) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(section == name ? .isSelected : [])
            }
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Chrome.raised)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: Chrome.line)))
    }

    var body: some View {
        GeometryReader { frame in
            VStack(spacing: 0) {
                Group {
                    if frame.size.width >= 680 {
                        HStack(spacing: 9) { identity(compact: false); navigation(compact:false).frame(width: 306); actions }
                    } else {
                        VStack(spacing: 8) {
                            identity(compact: true)
                            navigation(compact:frame.size.width < 310)
                        }
                    }
                }.padding(.horizontal, 12).padding(.vertical, 10)
                if expandedActions {
                    HStack(spacing: 5) {
                        action("Terminal", "terminal") { ctx.openView("term") }
                        action("Files", "folder") { ctx.openView("preview") }
                        action("Connect", "network") { ctx.show("ssh") }
                        action("Refresh", "arrow.clockwise") { generation = UUID() }
                    }.padding(.horizontal, 12).padding(.bottom, 10)
                }
                Color(nsColor: Chrome.line).frame(height: 1)
                sectionView(width: frame.size.width)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: Chrome.panel)).foregroundColor(Color(nsColor: Chrome.text))
        }
        .onChange(of: section) { value in
            guard live else { return }
            let previous = saveSection
            saveSection = Task {
                await previous?.value
                _ = try? await ctx.client.service("object", "UpdateObjectMeta",
                                                   ["block:" + ctx.blockID, ["host:tab": value.lowercased()]])
            }
        }
        .task(id: generation) {
            guard live else { return }
            connectionError = ""
            connected = false
            do {
                if host != "local" { _ = try await ctx.client.rpc("connensure", ["connname":host, "logblockid":ctx.blockID]) }
                connected = true
                if let details = try? await ctx.client.rpc("remotehostinfo", NSNull(), route: route, timeoutMS: 9000) as? ToolData {
                    info = details
                }
            } catch { if !Task.isCancelled { connectionError = error.localizedDescription } }
        }
    }

    @ViewBuilder private func sectionView(width: CGFloat) -> some View {
        if section == "Sessions" { Sessions(ctx: ctx, close: {}, all: false).padding(10) }
        else if !connectionError.isEmpty {
            VStack(spacing: 8) {
                Text("Host data unavailable").fontWeight(.semibold)
                Text(connectionError).lineLimit(4).help(connectionError).textSelection(.enabled).foregroundStyle(.secondary)
                Button("Retry") { generation = UUID() }
            }.padding(16)
        } else if live && !connected { ProgressView().controlSize(.small).padding(16) }
        else if section == "Processes" { ProcessPane(ctx: ctx, host: host, wide: width >= 490, compact: width < 300).padding(10) }
        else if section == "Ports" { PortsPane(ctx: ctx, host: host).padding(10) }
        else {
            HostOverview(info: info, data: telemetry, width: width)
                .task(id: generation) { if live { await watch() } }
        }
    }

    private func watch() async {
        let watcher = UUID().uuidString
        let sub = ctx.client.observe("sysinfo", scope: host) { event in
            if let sample = event["data"] as? ToolData { telemetry.record(sample) }
        }
        defer {
            ctx.client.removeObserver(sub)
            Task { _ = try? await ctx.client.rpc("remotesysinfowatch", ["watcherid": watcher, "active": false], route: route) }
        }
        do {
            let previous = try? await ctx.client.rpc("eventreadhistory", ["event": "sysinfo", "scope": host, "maxitems": 60], timeoutMS: 5000)
            for event in previous as? [ToolData] ?? [] {
                if let sample = event["data"] as? ToolData { telemetry.record(sample) }
            }
            while !Task.isCancelled {
                _ = try await ctx.client.rpc("remotesysinfowatch", ["watcherid": watcher, "active": true], route: route, timeoutMS: 9000)
                try await Task.sleep(nanoseconds: 10_000_000_000)
            }
        } catch { if !Task.isCancelled { connectionError = error.localizedDescription } }
    }
}

private struct Sample {
    let timestamp: Double
    var values: [String: Double] = [:]
}

private struct Telemetry {
    var samples: [Sample] = []
    var values: ToolData = [:]
    var gpus: [ToolData] = []
    var disks: [ToolData] = []

    mutating func record(_ raw: ToolData) {
        guard let ts = number(raw["ts"]), ts >= (samples.last?.timestamp ?? 0) - 60_000,
              !samples.contains(where: { $0.timestamp == ts }) else { return }
        let values = raw["values"] as? ToolData ?? [:]
        let gpus = raw["gpus"] as? [ToolData] ?? []
        var disks = raw["disks"] as? [ToolData] ?? []
        if disks.isEmpty, values["disk:percent"] != nil {
            var disk: ToolData = ["mount": "/"]
            for key in ["total", "used", "free", "percent"] { disk[key] = values["disk:" + key] }
            disks = [disk]
        }
        var sample = Sample(timestamp: ts)
        for key in ["cpu", "net:up", "net:down"] { sample.values[key] = number(values[key]) }
        sample.values["memory"] = percent(values["mem:used"], values["mem:total"])
        for (offset, gpu) in gpus.enumerated() {
            sample.values["GPU \(gpu["index"] as? Int ?? offset)"] = number(gpu["util"])
        }
        for disk in disks {
            if let mount = disk["mount"] as? String { sample.values["disk:" + mount] = number(disk["percent"]) }
        }
        // Live events can precede the history response. Only the latest sample needs process and core details.
        if let index = samples.firstIndex(where: { $0.timestamp > ts }) {
            samples.insert(sample, at: index)
        } else {
            self.values = values
            self.gpus = gpus
            self.disks = disks
            samples.append(sample)
            samples.removeAll { $0.timestamp < ts - 60_000 }
        }
        if samples.count > 90 { samples.removeFirst(samples.count - 90) }
    }
}

@MainActor
private struct Sparkline: View {
    let samples: [Sample]
    let key: String
    var compact = false
    var expanded = false

    var body: some View {
        let ink = Color(nsColor: Chrome.accent)
        let line = Color(nsColor: Chrome.line)
        let keys = key == "network" ? ["net:down", "net:up"] : [key]
        Canvas { context, size in
            guard let first = samples.first?.timestamp, let last = samples.last?.timestamp else { return }
            let duration = max(1000, last - first)
            let top = keys.count == 1 ? 100 : max(1, keys.compactMap { name in samples.compactMap { $0.values[name] }.max() }.max() ?? 0)
            if !compact {
                var mid = Path()
                mid.move(to: CGPoint(x: 0, y: size.height / 2))
                mid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(mid, with: .color(line), style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
            }
            for (index, name) in keys.enumerated() {
                let color = index == 0 ? ink : Color.teal
                var points = [CGPoint]()
                var previous = first
                func draw() {
                    guard let start = points.first, let end = points.last else { return }
                    if points.count == 1 {
                        context.fill(Path(ellipseIn: CGRect(x: start.x - 1.5, y: start.y - 1.5, width: 3, height: 3)), with: .color(color))
                    } else {
                        var path = Path()
                        path.addLines(points)
                        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
                        path.addLine(to: CGPoint(x: end.x, y: size.height))
                        path.addLine(to: CGPoint(x: start.x, y: size.height))
                        path.closeSubpath()
                        context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.32), color.opacity(0.02)]),
                                                                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    }
                    points.removeAll(keepingCapacity: true)
                }
                for sample in samples {
                    if sample.timestamp - previous > 4000 { draw() }
                    previous = sample.timestamp
                    guard let value = sample.values[name] else { draw(); continue }
                    let x = 2 + (size.width - 4) * (1 - (last - sample.timestamp) / duration)
                    let y = 2 + (size.height - 4) * (1 - min(1, value / top))
                    points.append(CGPoint(x: x, y: y))
                }
                draw()
            }
        }
        .frame(height: compact ? 20 : expanded ? 130 : 42)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(compact ? .clear : line.opacity(0.8), lineWidth: 0.7))
        .accessibilityHidden(true)
    }
}

private struct Resource: Identifiable {
    let id, icon, title, subtitle, value: String
    var gpu: ToolData?
}

@MainActor
private struct HostOverview: View {
    let info: ToolData
    let data: Telemetry
    let width: CGFloat
    @State private var selection: String?
    private var values: ToolData { data.values }
    private var sidebar: Bool { width >= 840 }
    private var accent: Color { Color(nsColor: Chrome.accent) }
    private var secondary: Color { Color(nsColor: Chrome.secondary) }
    private var line: Color { Color(nsColor: Chrome.line) }

    private var graphics: [Resource] {
        data.gpus.enumerated().map { offset, gpu in
            let title = "GPU \(gpu["index"] as? Int ?? offset)"
            return Resource(id: title, icon: "display", title: title, subtitle: gpu["name"] as? String ?? "",
                            value: metric(gpu["util"]), gpu: gpu)
        }
    }

    private var system: [Resource] {
        var items = [Resource]()
        let cores = info["numcpu"] as? Int ?? 0
        let model = (info["cpumodel"] as? String ?? "").replacingOccurrences(of: "(R)", with: "")
            .replacingOccurrences(of: "(TM)", with: "")
        let detail = [model, cores > 0 ? "\(cores) cores" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        if number(values["cpu"]) != nil || !model.isEmpty {
            items.append(Resource(id: "cpu", icon: "cpu", title: "CPU", subtitle: detail, value: metric(values["cpu"])))
        }
        if let memory = number(values["mem:total"]) {
            let used = values["mem:used"]
            items.append(Resource(id: "memory", icon: "memorychip", title: "Memory",
                                  subtitle: capacity(used, memory), value: metric(percent(used, memory))))
        }
        if values["net:down"] != nil || values["net:up"] != nil {
            items.append(Resource(id: "network", icon: "arrow.up.arrow.down", title: "Network", subtitle: "", value: ""))
        }
        if let disk = data.disks.max(by: { (number($0["percent"]) ?? 0) < (number($1["percent"]) ?? 0) }) {
            items.append(Resource(id: "disks", icon: "internaldrive", title: "Disks",
                                  subtitle: disk["mount"] as? String ?? "", value: metric(disk["percent"])))
        }
        return items
    }

    private var gpuSummary: String {
        var parts = [String]()
        if let model = data.gpus.first?["name"] as? String, data.gpus.allSatisfy({ $0["name"] as? String == model }) {
            if width >= 500 { parts.append("\(data.gpus.count) × " + model) }
        }
        if let driver = info["gpudriver"] as? String, !driver.isEmpty { parts.append("Driver " + driver) }
        if let cuda = info["cudaversion"] as? String, !cuda.isEmpty { parts.append("CUDA " + cuda) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let gpus = graphics
        let resources = system
        let all = gpus + resources
        let selected = all.first { $0.id == selection }
        HStack(spacing: 0) {
            if sidebar {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        shortcut(nil, active: selected == nil)
                        ForEach(all) { shortcut($0, active: $0.id == selected?.id) }
                    }.padding(8)
                }.frame(width: min(218, width * 0.21))
                line.frame(width: 1)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let selected {
                        if !sidebar {
                            Button { selection = nil } label: { Label("Summary", systemImage: "chevron.left") }
                                .buttonStyle(.plain).foregroundColor(accent)
                        }
                        card(selected, expanded: true)
                    } else {
                        if !gpus.isEmpty {
                            if !gpuSummary.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    Text(gpus.count == 1 ? "GPU" : "GPUs").fontWeight(.semibold)
                                    Text(gpuSummary).foregroundColor(secondary).font(.system(size: 11))
                                }.padding(.horizontal, 2)
                            }
                            grid(gpus, columns: width >= 1300 && gpus.count >= 3 ? 3 : 2)
                        }
                        grid(resources, columns: 2)
                        if data.samples.isEmpty {
                            ProgressView("Waiting for host metrics…").controlSize(.small).frame(maxWidth: .infinity)
                        } else if all.isEmpty {
                            Text("No host metrics available").foregroundColor(secondary)
                        }
                    }
                }
                .padding(width >= 680 ? 14 : 10)
            }.id(selected?.id)
        }
        .font(.system(size: 12)).monospacedDigit()
    }

    private func grid(_ items: [Resource], columns: Int) -> some View {
        let count = width >= 630 ? columns : 1
        return ForEach(Array(stride(from: 0, to: items.count, by: count)), id: \.self) { start in
            HStack(alignment: .top, spacing: 10) {
                ForEach(items[start..<min(start + count, items.count)]) { card($0, expanded: false) }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortcut(_ item: Resource?, active: Bool) -> some View {
        Button { selection = item?.id } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: item?.icon ?? "square.grid.2x2.fill").foregroundColor(secondary).frame(width: 14)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item?.title ?? "Summary").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        if let item { Text(item.value).foregroundColor(accent).fontWeight(.medium) }
                    }
                    if let item {
                        Text(summary(item)).font(.system(size: 10.5)).foregroundColor(secondary).lineLimit(1)
                        if item.id != "disks" { Sparkline(samples: data.samples, key: item.id, compact: true) }
                    }
                }
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 8).fill(active ? Color(nsColor: Chrome.hover) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func summary(_ item: Resource) -> String {
        if let gpu = item.gpu {
            let memory = capacity(gpu["memused"], gpu["memtotal"], bytes: true)
            return number(gpu["temp"]) == nil ? memory : memory + " · " + metric(gpu["temp"], " °C")
        }
        if item.id == "cpu", let load = number(values["load:1"]) { return "Load " + metric(load, "", decimals: 2) }
        if item.id == "network" { return "↓ " + rate(values["net:down"]) + "  ↑ " + rate(values["net:up"]) }
        return item.subtitle
    }

    private func card(_ item: Resource, expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: width < 630 ? 8 : 10) {
            Button { selection = expanded ? nil : item.id } label: {
                HStack(spacing: 9) {
                    Image(systemName: item.icon).font(.system(size: 13, weight: .semibold)).foregroundColor(accent)
                        .frame(width: 27, height: 27)
                        .background(RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 13, weight: .semibold))
                        if !item.subtitle.isEmpty && item.id != "disks" {
                            Text(item.subtitle).font(.system(size: 11)).foregroundColor(secondary)
                                .lineLimit(expanded ? 3 : 1).help(item.subtitle)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !item.value.isEmpty && item.id != "disks" {
                        Text(item.value).font(.system(size: 20, weight: .semibold)).foregroundColor(accent)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(expanded ? "Back to summary" : "View " + item.title)
            if item.id != "disks" {
                Sparkline(samples: data.samples, key: item.id, expanded: expanded)
            }
            if let gpu = item.gpu { graphicsDetails(gpu, expanded: expanded) }
            else if item.id == "cpu" { processor }
            else if item.id == "memory" { memory }
            else if item.id == "network" {
                HStack(alignment: .top) {
                    stat("↓ Download", rate(values["net:down"]), color: accent)
                    stat("↑ Upload", rate(values["net:up"]), color: .teal)
                }
            } else if item.id == "disks" { disks(expanded: expanded) }
        }
        .padding(width >= 680 ? 14 : 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color(nsColor: Chrome.raised)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(line))
    }

    private func meter(_ percentage: Double, color: Color) -> some View {
        GeometryReader { frame in
            Capsule().fill(line)
            Capsule().fill(color).frame(width: frame.size.width * min(1, max(0, percentage / 100)))
        }.frame(height: 5)
    }

    private func stat(_ name: String, _ value: String, color: Color? = nil, progress: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 10.5)).foregroundColor(secondary)
            Text(value).fontWeight(.semibold).foregroundColor(color ?? Color(nsColor: Chrome.text)).help(value)
            if let progress { meter(progress, color: accent) }
        }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func graphicsDetails(_ gpu: ToolData, expanded: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if number(gpu["memused"]) != nil {
                stat("Memory", capacity(gpu["memused"], gpu["memtotal"], bytes: true),
                     progress: percent(gpu["memused"], gpu["memtotal"])).frame(minWidth: 86)
            }
            if let temp = number(gpu["temp"]) {
                stat("Temperature", metric(temp, " °C"), color: temp >= 88 ? .red : temp >= 78 ? .orange : nil)
            }
            if let draw = number(gpu["power"]) {
                let limit = number(gpu["powerlimit"]).map { "/" + metric($0, "") } ?? ""
                stat("Power", metric(draw, "") + limit + " W")
            }
        }
        if expanded {
            HStack(alignment: .top) {
                if let n = number(gpu["clocksm"]) { stat("Core clock", metric(n, " MHz")) }
                if let n = number(gpu["clockmem"]) { stat("Memory clock", metric(n, " MHz")) }
                if let n = number(gpu["fan"]) { stat("Fan", metric(n)) }
            }
        }
        if let rows = gpu["processes"] as? [ToolData], !rows.isEmpty {
            line.frame(height: 1)
            VStack(spacing: 5) {
                gpuProcessRow(command: "Command", pid: "PID", user: "User", memory: "VRAM")
                    .font(.system(size: 10, weight: .medium)).foregroundColor(secondary)
                ForEach(Array(rows.prefix(expanded ? rows.count : 4).enumerated()), id: \.offset) { _, process in
                    gpuProcessRow(command: process["command"] as? String ?? "—",
                                  pid: (process["pid"] as? Int).map(String.init) ?? "—",
                                  user: process["user"] as? String ?? "—", memory: capacity(process["memused"], bytes: true))
                        .font(.system(size: 11)).textSelection(.enabled)
                }
            }
            if !expanded, rows.count > 4 {
                Button("Show all \(rows.count) processes") { selection = "GPU \(gpu["index"] as? Int ?? 0)" }
                    .buttonStyle(.plain).foregroundColor(accent)
            }
        }
    }

    private func gpuProcessRow(command: String, pid: String, user: String, memory: String) -> some View {
        HStack(spacing: 7) {
            Text(command).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(command)
            Text(pid).foregroundColor(secondary).frame(width: 52, alignment: .trailing).minimumScaleFactor(0.86)
            Text(user).foregroundColor(secondary).frame(width: width < 370 ? 42 : 58, alignment: .leading).help(user)
            Text(memory).frame(width: 57, alignment: .trailing).minimumScaleFactor(0.9)
        }.lineLimit(1)
    }

    @ViewBuilder private var processor: some View {
        let averages = ["load:1", "load:5", "load:15"].compactMap { number(values[$0]) }
        if !averages.isEmpty {
            HStack(spacing: 6) {
                Text("Load average").foregroundColor(secondary)
                Text(averages.map { metric($0, "", decimals: 2) }.joined(separator: " · "))
            }.font(.system(size: 11)).help("1, 5 and 15 minutes")
        }
        let cores = values.keys.filter { $0.hasPrefix("cpu:") }.compactMap { Int($0.dropFirst(4)) }.sorted().prefix(256)
        if !cores.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 10, maximum: 14), spacing: 3)], spacing: 3) {
                ForEach(cores, id: \.self) { core in
                    let load = number(values["cpu:\(core)"])
                    let label = "Core \(core) · " + metric(load)
                    RoundedRectangle(cornerRadius: 3).fill(accent.opacity(0.18 + 0.82 * min(1, (load ?? 0) / 100)))
                        .frame(height: 10).help(label).accessibilityLabel(label)
                }
            }
        }
    }

    private var memory: some View {
        HStack(alignment: .top, spacing: 6) {
            stat("Used", capacity(values["mem:used"]))
            if let available = number(values["mem:available"]) { stat("Available", capacity(available)) }
            if let swap = number(values["swap:used"]) {
                stat("Swap", capacity(swap, values["swap:total"]), progress: percent(swap, values["swap:total"]))
            }
        }
    }

    private func disks(expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(data.disks.enumerated()), id: \.offset) { _, disk in
                let mount = disk["mount"] as? String ?? "Disk"
                let usage = number(disk["percent"])
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Text(mount).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(mount)
                        Text(capacity(disk["used"], disk["total"])).foregroundColor(secondary)
                        Text(metric(usage)).fontWeight(.semibold)
                    }.lineLimit(1).font(.system(size: 11))
                    if let usage { meter(usage, color: usage >= 90 ? .orange : accent) }
                    if expanded || data.disks.count == 1 { Sparkline(samples: data.samples, key: "disk:" + mount) }
                }
            }
        }
    }
}

@MainActor
private struct ProcessPane: View {
    let ctx: ToolContext
    let host: String
    let wide: Bool
    let compact: Bool
    @State private var query = ""
    @State private var sort = "cpu"
    @State private var descending = true
    @State private var rows = [ToolData]()
    @State private var error = ""
    @State private var loading = true
    @State private var refresh = UUID()
    @State private var limit = 100
    @State private var total = 0
    @State private var hasCPU = false
    @State private var hovered: Int?
    private var route: String { "conn:" + host }
    private var secondary: Color { Color(nsColor: Chrome.secondary) }

    private func signal(_ item: ToolData, name: String) {
        guard let pid = item["pid"] as? Int, pid > 1,
              confirmAction("Send \(name) to process \(pid)?", item["command"] as? String ?? "") else { return }
        Task {
            do { _ = try await ctx.client.rpc("remoteprocesssignal", ["pid":pid,"signal":name], route:route) }
            catch { self.error = error.localizedDescription }
        }
    }
    private func column(_ title: String, _ key: String) -> some View {
        Button {
            if sort == key { descending.toggle() }
            else { sort = key; descending = key == "cpu" || key == "mem" }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key { Image(systemName: descending ? "chevron.down" : "chevron.up").font(.system(size: 8)) }
            }.foregroundColor(sort == key ? Color(nsColor: Chrome.accent) : secondary)
        }
        .buttonStyle(.plain).help("Sort by " + title)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if !compact { column("PID", "pid").frame(width: 44, alignment: .leading) }
            column("Command", "command").frame(maxWidth: .infinity, alignment: .leading)
            if wide { column("User", "user").frame(width: 74, alignment: .leading) }
            column("CPU", "cpu").frame(width: 49, alignment: .trailing)
            column("Memory", "mem").frame(width: 61, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
        .padding(7).background(Color(nsColor: Chrome.raised))
    }

    private func process(_ row: ToolData) -> some View {
        let pid = row["pid"] as? Int
        let command = row["command"] as? String ?? "—"
        return HStack(spacing: 6) {
            if !compact { Text(metric(pid, "")).foregroundColor(secondary).frame(width: 44, alignment: .leading) }
            Text(command).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                .help("PID " + metric(pid, "") + " · " + command)
            if wide {
                Text(row["user"] as? String ?? "—").foregroundColor(secondary).frame(width: 74, alignment: .leading)
            }
            Text(hasCPU ? metric(row["cpu"], decimals: 1) : "—").frame(width: 49, alignment: .trailing)
            Text(capacity(row["mem"], bytes: true)).frame(width: 61, alignment: .trailing)
        }
        .font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.86)
        .padding(.horizontal, 7).frame(height: 26)
        .background(hovered == pid ? Color(nsColor: Chrome.hover) : .clear)
        .contentShape(Rectangle()).onHover { active in
            if active { hovered = pid }
            else if hovered == pid { hovered = nil }
        }.contextMenu {
            Button("Copy Command") { copyToolText(command) }
            ForEach(["SIGTERM","SIGINT","SIGHUP","SIGKILL"], id: \.self) { name in
                Button(name + "…") { signal(row, name: name) }.disabled((pid ?? 0) <= 1)
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(secondary)
                TextField("Search processes", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundColor(secondary).help("Clear search")
                }
                if loading { ProgressView().controlSize(.small) }
                else { Text(String(total)).foregroundColor(secondary).monospacedDigit() }
            }
            .font(.system(size: 12)).padding(7)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: Chrome.raised)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: Chrome.line)))
            if !error.isEmpty {
                HStack {
                    Text(error).lineLimit(3).help(error).textSelection(.enabled).foregroundStyle(.orange)
                    Spacer()
                    Button("Refresh") { refresh = UUID() }.controlSize(.small)
                }
            }
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section(header: header) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in process(row) }
                        if rows.isEmpty && !loading && error.isEmpty {
                            Text(query.isEmpty ? "No processes to show" : "No matching processes")
                                .foregroundStyle(.secondary).padding(10)
                        }
                        if total > limit { Button("Show More (\(total) matches)") { limit += 100 }.padding(7) }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 7))
        }.onChange(of: query) { _ in limit = 100 }
        .task(id: "\(refresh),\(sort),\(descending),\(limit),\(query)") {
            loading = true
            error = ""
            do {
                if !query.isEmpty { try await Task.sleep(nanoseconds: 200_000_000) }
                let widget = UUID().uuidString
                defer { Task { _ = try? await ctx.client.rpc("remoteprocesslist", ["widgetid":widget,"release":true], route:route) } }
                while !Task.isCancelled {
                    let result = try await ctx.client.rpc("remoteprocesslist",
                        ["widgetid":widget, "interval":2000, "limit":limit, "textsearch":query,
                         "sortby":sort, "sortdesc":descending], route:route, timeoutMS:8000) as? ToolData
                    try Task.checkCancellation()
                    rows = result?["processes"] as? [ToolData] ?? []
                    hasCPU = result?["hascpu"] as? Bool ?? rows.contains { (number($0["cpu"]) ?? 0) > 0 }
                    total = result?["filteredcount"] as? Int ?? rows.count
                    loading = false
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
            } catch {
                if !Task.isCancelled {
                    loading = false
                    rows = []
                    total = 0
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
