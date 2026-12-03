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
        ["ssh", "ai", "fix", "explain", "history", "inspector", "sessions", "palette", "settings",
         "help", "workspaces", "tabs", "widget", "rename-workspace", "rename-tab"].contains(command)
    }

    static func matching(_ rows: [Self], query: String) -> [Self] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = trimmed.split(whereSeparator: \.isWhitespace)
        if terms.isEmpty { return rows }
        let matched = rows.filter { row in
            let text = row.title + " " + row.group + " " + row.shortcut + " " + row.command
            return terms.allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
        }
        let lower = trimmed.lowercased()
        return matched.sorted { a, b in
            let aPrefix = a.title.lowercased().hasPrefix(lower)
            let bPrefix = b.title.lowercased().hasPrefix(lower)
            if aPrefix != bPrefix { return aPrefix }
            let aTitle = a.title.lowercased().contains(lower)
            let bTitle = b.title.lowercased().contains(lower)
            if aTitle != bTitle { return aTitle }
            return false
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
        Self(group: "Terminal", title: "Clear Terminal", symbol: "trash", command: "clear-terminal", shortcut: "⌘K"),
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searching = !trimmed.isEmpty
        let rows = WorkspaceChoice.matching(entries, query: query)
        let hasBack = (NSApp.keyWindow.flatMap { ToolPanels.shared.surface(in: $0)?.depth } ?? 1) > 1
        let escLabel = hasBack ? "Esc  Back" : "Esc  Close"

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PaletteSearch(query: $query, navigate: { step in
                    hovered = nil
                    if !rows.isEmpty { selected = (selected + step + rows.count) % rows.count }
                }, run: {
                    if rows.indices.contains(selected) { pick(rows[selected]) }
                    else if create == "new-workspace" && rows.isEmpty { add("new-workspace") }
                }, close: close, placeholder: placeholder)
                .frame(height: 28)
                if let create {
                    Button { add(create) } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(.gtSecondary)
                        .accessibilityLabel(create == "new-tab" ? "New Tab" : "New Workspace")
                }
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if rows.isEmpty {
                            HStack {
                                Text("No matches")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(Color(nsColor: Chrome.secondary))
                                Spacer()
                                Button("Clear search") { query = "" }.buttonStyle(.gtGhostCompact)
                            }.padding(10)
                        }
                        ForEach(rows.indices, id: \.self) { i in
                            if !searching && (i == 0 || rows[i - 1].group != rows[i].group) {
                                Text(rows[i].group)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(Color(nsColor: Chrome.secondary))
                                    .padding(.leading, 10)
                                    .padding(.top, i == 0 ? 4 : 10)
                                    .padding(.bottom, 2)
                            }
                            entry(rows[i], index: i, showGroup: searching).id(i)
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
            HStack(spacing: 12) {
                Text(rows.isEmpty
                     ? (create == "new-workspace" ? "↩  New Workspace   ·   \(escLabel)" : escLabel)
                     : "↑ ↓  Choose   ·   ↩  Open   ·   \(escLabel)")
                    .font(.system(size: 11))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                Spacer()
            }
        }
    }

    private func defaultIndex(_ rows: [WorkspaceChoice]) -> Int {
        guard query.isEmpty, create != nil else { return 0 }
        return rows.firstIndex(where: { $0.current }) ?? 0
    }

    private func entry(_ row: WorkspaceChoice, index: Int, showGroup: Bool) -> some View {
        let accent = Color(nsColor: Chrome.accent)
        return Button { pick(row) } label: {
            HStack(spacing: 10) {
                Image(systemName: row.symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 18)
                    .foregroundColor(row.destructive ? .red : accent)
                Text(row.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(row.destructive ? .red : Color(nsColor: Chrome.text))
                if showGroup && !row.group.isEmpty {
                    Text(row.group)
                        .font(.system(size: 11))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                }
                Spacer(minLength: 0)
                if row.current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(accent)
                }
                if !row.shortcut.isEmpty {
                    GTKeycap(shortcut: row.shortcut)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(index == selected ? accent.opacity(0.16)
                      : (hovered == index ? Color(nsColor: Chrome.hover) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(row.title)
        .onHover { inside in if inside { hovered = index } else if hovered == index { hovered = nil } }
        .accessibilityAddTraits(row.current ? [.isSelected] : [])
    }
}

@MainActor
struct WorkspaceNameField: View {
    @State var name: String
    var button: String
    var cancel: (() -> Void)? = nil
    var confirm: (String) -> Void
    @FocusState private var focused: Bool

    private var value: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit { if !value.isEmpty { confirm(value) } }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Chrome.control)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: focused ? Chrome.accent : Chrome.line), lineWidth: 1))
            HStack(spacing: 8) {
                Spacer()
                if let cancel {
                    Button("Cancel", action: cancel).buttonStyle(.gtSecondary)
                }
                Button(button) { confirm(value) }
                    .buttonStyle(.gtPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(value.isEmpty)
            }
        }
        .onAppear {
            focused = true
            DispatchQueue.main.async {
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.selectAll(nil)
                }
            }
        }
    }
}

@MainActor
func workspaceNotice(_ title: String, _ text: String, in window: WorkspaceWindow) {
    let long = text.count > 260
    ToolPanels.shared.show(title, size: NSSize(width: 440, height: long ? 260 : 200), fitContent: !long, in: window.host) { close in
        VStack(alignment: .leading, spacing: 14) {
            if long {
                ScrollView {
                    Text(text)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(nsColor: Chrome.text))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(nsColor: Chrome.text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("OK", action: close)
                    .buttonStyle(.gtPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
