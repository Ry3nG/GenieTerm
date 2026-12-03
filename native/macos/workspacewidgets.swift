// Copyright 2026, GenieTerm. Apache-2.0.

import SwiftUI

struct WorkspaceWidget: Identifiable {
    let id: String
    let name: String
    let hint: String
    let symbol: String
    let color: String
    let order: Int
    let definition: ToolData
    let magnified: Bool
    var meta: ToolData { definition["meta"] as? ToolData ?? [:] }
    var kind: String { meta["view"] as? String ?? "" }

    static func list(_ config: ToolData, workspaceID: String) -> [Self] {
        config.compactMap { id, item -> Self? in
            guard let data = item as? ToolData, data["display:hidden"] as? Bool != true,
                  let def = data["blockdef"] as? ToolData else { return nil }
            if let ids = data["workspaces"] as? [String], !ids.isEmpty && !ids.contains(workspaceID) { return nil }
            let label = data["label"] as? String ?? id
            let icon = (data["icon"] as? String)?.components(separatedBy: "@").last ?? ""
            let icons = ["square-terminal": "terminal", "terminal": "terminal", "folder": "folder",
                         "server": "server.rack", "globe": "globe", "code": "chevron.left.forwardslash.chevron.right",
                         "gear": "gearshape", "star": "star", "book": "book"]
            return Self(id: id, name: label, hint: data["description"] as? String ?? label,
                        symbol: icons[icon] ?? "square.grid.2x2", color: data["color"] as? String ?? "",
                        order: data["display:order"] as? Int ?? 0, definition: def,
                        magnified: data["magnified"] as? Bool ?? false)
        }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    // The standard actions are already listed in Tools. Do include overridden
    // definitions, even if they still use the original built-in IDs.
    var isStandardAction: Bool {
        let defaults: [String: [String: String]] = [
            "terminal": ["view": "term", "controller": "shell"],
            "files": ["view": "preview", "file": "~"],
            "host": ["view": "host"]
        ]
        guard id == "defwidget@" + name, let expected = defaults[name] else { return false }
        return !magnified && definition.count == 1 && meta as? [String: String] == expected
    }

    // Do not run commands or scripts from a synced widget definition implicitly.
    // New metadata keys are reviewed by default, as are files and shell overrides.
    var needsReview: Bool {
        let safe = ["view", "file", "connection", "cmd:cwd", "controller", "url", "edit",
                    "host:tab", "frame:icon", "frame:title", "icon", "icon:color", "display:name"]
        return definition.keys.contains { $0 != "meta" } ||
            meta.keys.contains { !safe.contains($0) } ||
            (meta["controller"] != nil && meta["controller"] as? String != "shell")
    }

    func resolved(connection: String, cwd: String?) -> ToolData {
        guard ["host", "processviewer", "sysinfo", "preview"].contains(kind), meta["connection"] == nil else { return definition }
        var result = definition
        var values = meta
        if !connection.isEmpty, connection != "local", !connection.hasPrefix("local:") { values["connection"] = connection }
        if kind == "preview", let cwd, !cwd.isEmpty, values["file"] == nil || values["file"] as? String == "~" {
            values["file"] = cwd
        }
        result["meta"] = values
        return result
    }
}

@MainActor
struct WidgetRail: View {
    let widgets: [WorkspaceWidget]
    let run: (String, String) -> Void
    @State private var hovered: String?

    var body: some View {
        HStack(spacing: 0) {
            Color(nsColor: Chrome.subtleLine).frame(width: 1)
            VStack(spacing: 4) {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(widgets) { widget in
                            let hot = hovered == widget.id
                            Button { run("widget", widget.id) } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: widget.symbol)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(tint(widget.color, hot: hot))
                                    Text(widget.name)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(Color(nsColor: hot ? Chrome.text : Chrome.secondary))
                                        .lineLimit(1)
                                }
                                .frame(width: 46, height: 44)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(hot ? Color(nsColor: Chrome.hover) : .clear))
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help(widget.name == widget.hint ? widget.name : widget.name + " · " + widget.hint)
                            .onHover { inside in
                                if inside { hovered = widget.id } else if hovered == widget.id { hovered = nil }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                GTIconButton(symbol: "gearshape", label: "Settings", size: 32, symbolSize: 13) {
                    run("settings", "")
                }
                .padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func tint(_ hex: String, hot: Bool) -> Color {
        guard hex.hasPrefix("#"), hex.count == 7, let rgb = Int(hex.dropFirst(), radix: 16) else {
            return Color(nsColor: hot ? Chrome.text : Chrome.secondary)
        }
        let r = Double(rgb >> 16) / 255
        let g = Double((rgb >> 8) & 255) / 255
        let b = Double(rgb & 255) / 255
        // Ensure pale dark-mode hex colors remain legible in Light Mode.
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        if !Chrome.isDark(), luma > 0.72 {
            return Color(red: r * 0.62, green: g * 0.62, blue: b * 0.62)
        }
        return Color(red: r, green: g, blue: b)
    }
}

extension WorkspaceManager {
    func openWidget(_ id: String, in window: WorkspaceWindow) async throws {
        guard let tab = window.active, let pane = tab.focusedPane,
              let widget = window.host.widgets.first(where: { $0.id == id }) else { return }
        guard ["term", "host", "processviewer", "sysinfo", "preview", "codeeditor", "web", "webview", "waveconfig", "vdom"]
            .contains(widget.kind) else { throw Self.failure("Unsupported widget view: " + widget.kind) }
        let def = widget.resolved(connection: blockConnection(pane.object), cwd: pane.terminal?.cwd ?? pane.meta["cmd:cwd"] as? String)
        let launch: () async throws -> Void = {
            guard self.windows[window.id] === window, window.active === tab, tab.focusedPane === pane else { return }
            try await self.addBlock(definition: def, in: window, magnified: widget.magnified)
        }
        guard widget.needsReview else { try await launch(); return }
        let bytes = try JSONSerialization.data(withJSONObject: def, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let text = String(decoding: bytes, as: UTF8.self)
        ToolPanels.shared.show("Review Widget", in: window.host) { close in
            VStack(alignment: .leading, spacing: 12) {
                Text(widget.name).font(.headline)
                Text("This widget can supply commands, settings or files. Open it only if you trust its definition.")
                ScrollView {
                    Text(verbatim: text).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    Button("Cancel", action: close)
                    Button("Open Widget") { close(); self.enqueue(launch) }
                }
            }
        }
    }
}
