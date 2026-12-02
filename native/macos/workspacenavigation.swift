// Copyright 2026, GenieTerm. Apache-2.0.

import SwiftUI

struct WorkspaceChoice {
    var group: String
    var title: String
    var symbol: String
    var command: String
    var value: String = ""
    var current = false
    var shortcut: String = ""
    var destructive: Bool { command == "delete-workspace" || command == "close-block" }

    // Keep the previous page available to Back when the destination is another tool.
    var opensPage: Bool {
        ["ssh", "ai", "fix", "explain", "history", "search", "inspector", "sessions", "palette", "settings",
         "help", "workspaces", "tabs", "widget", "rename-workspace", "rename-tab"].contains(command)
    }

    static func matching(_ rows: [Self], query: String) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        if terms.isEmpty { return rows }
        return rows.filter { row in
            let text = row.title + " " + row.group + " " + row.shortcut + " " + row.command
            return terms.allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    static let split = [
        Self(group: "Layout", title: "Split Right", symbol: "rectangle.split.2x1", command: "split-right", shortcut: "⌘D"),
        Self(group: "Layout", title: "Split Down", symbol: "rectangle.split.1x2", command: "split-down", shortcut: "⇧⌘D")
    ]
    static let files = Self(group: "Open", title: "Files", symbol: "folder", command: "files")
    static let host = Self(group: "Open", title: "Host Monitor", symbol: "server.rack", command: "host")
    static let ssh = Self(group: "Terminal", title: "SSH Connections", symbol: "network", command: "ssh", shortcut: "⌘G")
    static let history = Self(group: "Terminal", title: "Command History", symbol: "clock.arrow.circlepath", command: "history")
    static let tools = [
        Self(group: "Open", title: "New Terminal", symbol: "terminal", command: "terminal"),
        files, host,
        Self(group: "Open", title: "Editor", symbol: "doc.text", command: "editor"),
        Self(group: "Open", title: "Browser", symbol: "globe", command: "browser")
    ] + split + [
        Self(group: "Layout", title: "All Tabs", symbol: "rectangle.stack", command: "tabs"),
        Self(group: "Layout", title: "Workspaces", symbol: "square.stack.3d.up", command: "workspaces"),
        ssh, history,
        Self(group: "Terminal", title: "Command AI", symbol: "sparkles", command: "ai", shortcut: "⇧⌘Space"),
        Self(group: "Terminal", title: "Durable Sessions", symbol: "link", command: "sessions"),
        Self(group: "GenieTerm", title: "Command Palette", symbol: "magnifyingglass", command: "palette", shortcut: "⇧⌘P"),
        Self(group: "GenieTerm", title: "Settings", symbol: "gearshape", command: "settings", shortcut: "⌘,"),
        Self(group: "GenieTerm", title: "Quick Start", symbol: "questionmark.circle", command: "help")
    ]
}

@MainActor
struct WorkspaceBrowser: View {
    let entries: [WorkspaceChoice]
    var placeholder = "Find an action"
    var create: String?
    let close: () -> Void
    let choose: (String, String) -> Void
    @State private var query = ""
    @State private var selected = 0
    @State private var opened = false
    @State private var hovered: Int?

    private func pick(_ row: WorkspaceChoice) {
        if !row.opensPage { close() }
        choose(row.command, row.value)
    }

    private func add(_ command: String) {
        if command == "new-tab" { close() }
        choose(command, query)
    }

    var body: some View {
        let rows = WorkspaceChoice.matching(entries, query: query)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PaletteSearch(query: $query, navigate: { step in
                    if !rows.isEmpty { selected = (selected + step + rows.count) % rows.count }
                }, run: {
                    if rows.indices.contains(selected) { pick(rows[selected]) }
                    else if create == "new-workspace" && rows.isEmpty { add("new-workspace") }
                }, close: close, placeholder: placeholder)
                .frame(height: 26)
                if let create {
                    Button { add(create) } label: { Label("New", systemImage: "plus") }
                        .accessibilityLabel(create == "new-tab" ? "New Tab" : "New Workspace")
                }
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if rows.isEmpty {
                            HStack {
                                Text("No matches").foregroundStyle(.secondary)
                                Spacer()
                                Button("Clear search") { query = "" }.buttonStyle(.link)
                            }.padding(10)
                        }
                        ForEach(rows.indices, id: \.self) { i in
                            if i == 0 || rows[i - 1].group != rows[i].group {
                                Text(rows[i].group).font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 10)
                            }
                            entry(rows[i], index: i).id(i)
                        }
                    }
                }
                .onAppear {
                    if !opened { selected = defaultIndex(rows); opened = true }
                    reader.scrollTo(selected)
                }
                .onChange(of: query) { _ in
                    hovered = nil
                    selected = defaultIndex(rows)
                    reader.scrollTo(selected)
                }
                .onChange(of: selected) { reader.scrollTo($0) }
            }
            Text(rows.isEmpty
                 ? (create == "new-workspace" ? "↩  New Workspace     Esc  Back" : "Esc  Back")
                 : "↑ ↓  Choose     ↩  Open     Esc  Back").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func defaultIndex(_ rows: [WorkspaceChoice]) -> Int {
        guard query.isEmpty, create != nil else { return 0 }
        return rows.firstIndex(where: { $0.current }) ?? 0
    }

    private func entry(_ row: WorkspaceChoice, index: Int) -> some View {
        Button { pick(row) } label: {
            HStack(spacing: 10) {
                Image(systemName: row.symbol).frame(width: 18)
                    .foregroundColor(row.destructive ? .red : .accentColor)
                Text(row.title).lineLimit(1).truncationMode(.middle)
                    .foregroundColor(row.destructive ? .red : .primary)
                Spacer(minLength: 0)
                if row.current { Image(systemName: "checkmark").foregroundColor(.accentColor) }
                if !row.shortcut.isEmpty { Text(row.shortcut).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).frame(height: 31)
            .background(index == selected ? Color.accentColor.opacity(0.18) : (hovered == index ? Color(nsColor: Chrome.hover) : Color.clear))
            .cornerRadius(6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(row.title)
        .onHover { inside in if inside { hovered = index } else if hovered == index { hovered = nil } }
        .accessibilityAddTraits(row.current ? [.isSelected] : [])
    }
}

@MainActor
struct WorkspaceNameField: View {
    @State var name: String
    var button: String
    var confirm: (String) -> Void
    @FocusState private var focused: Bool

    private var value: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                .controlSize(.large).focused($focused)
            HStack {
                Spacer()
                Button(button) { confirm(value) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(value.isEmpty)
            }
        }.onAppear { focused = true }
    }
}

@MainActor
func workspaceNotice(_ title: String, _ text: String, in window: WorkspaceWindow) {
    ToolPanels.shared.show(title, size: NSSize(width: 460, height: 215), in: window.host) { _ in
        ScrollView {
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
