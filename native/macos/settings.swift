// Copyright 2026, GenieTerm. Apache-2.0.

import SwiftUI

struct SettingsEdits {
    static func validEndpoint(_ text: String) -> Bool {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }

    static func values(_ draft: ToolData) throws -> ToolData {
        var result = draft
        for (key, raw) in draft {
            guard let string = raw as? String else { continue }
            let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { result[key] = NSNull(); continue }
            result[key] = text
            switch key {
            case "window:tilegapsize":
                guard let points = Int(text), (0...32).contains(points) else {
                    throw FileProblem("Use a pane gap from 0 to 32 points.")
                }
                result[key] = points
            case "window:maxtabcachesize":
                guard let count = Int(text), (1...64).contains(count) else {
                    throw FileProblem("Keep between 1 and 64 tab views per window.")
                }
                result[key] = count
            case "term:fontsize", "editor:fontsize":
                guard let size = Double(text), (8...48).contains(size) else {
                    throw FileProblem("Use a font size from 8 to 48.")
                }
                result[key] = size
            case "term:scrollback":
                guard let lines = Int(text), (0...50_000).contains(lines) else {
                    throw FileProblem("Use 0 to 50,000 lines of scrollback.")
                }
                result[key] = lines
            case "term:notifyafter":
                guard let seconds = Double(text), seconds.isFinite, seconds >= 0 else {
                    throw FileProblem("Use a positive time in seconds or 0 to turn off notifications.")
                }
                result[key] = seconds
            case "term:localshellpath":
                let path = (text as NSString).expandingTildeInPath
                var directory: ObjCBool = false
                guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &directory),
                      !directory.boolValue, FileManager.default.isExecutableFile(atPath: path) else {
                    throw FileProblem("Choose an executable shell.")
                }
                result[key] = path
            case "commandai:baseurl":
                guard validEndpoint(text) else { throw FileProblem("Enter an HTTP or HTTPS endpoint without credentials.") }
            case "web:defaultsearch":
                guard text.contains("{query}"), validEndpoint(text.replacingOccurrences(of: "{query}", with: "example")) else {
                    throw FileProblem("The search address must contain {query}.")
                }
            default: break
            }
        }
        return result
    }
}

// Window-owned preferences survive switching tabs and dismissing the settings
// page. The API key stays in the view and is never added to this draft.
@MainActor
final class SettingsDraft: ObservableObject {
    @Published var values: ToolData = [:]
    @Published var widgets: Bool?
    @Published var applying = false
    var category = "Terminal"
    var hasChanges: Bool { widgets != nil || !values.isEmpty }

    func discard() {
        values = [:]
        widgets = nil
    }
}

@MainActor
struct NativeSettings: View {
    let ctx: ToolContext
    let close: () -> Void
    private let isPage: Bool
    @StateObject private var edits: SettingsDraft

    init(ctx: ToolContext, close: (() -> Void)? = nil) {
        self.ctx = ctx
        self.close = close ?? {}
        isPage = close != nil
        let window = ctx.anchor?.window as? WorkspaceWindow
        let retained = close == nil ? nil : window?.settingsDraft()
        _edits = StateObject(wrappedValue: retained ?? SettingsDraft())
    }

    @State private var tab = "Terminal"
    @State private var settings: ToolData = [:]
    @State private var workspaceID: String?
    @State private var widgets = false
    @State private var reverting = false
    @State private var choices: String?
    private var hasChanges: Bool { edits.hasChanges }
    private var draft: ToolData { edits.values }
    private var canRevert: Bool { ready && (hasChanges || !key.isEmpty) }
    @State private var themes: [String] = []
    @State private var ai: ToolData = [:]
    @State private var models: [String] = []
    @State private var key = ""
    @State private var busy = false
    @State private var ready = false
    @State private var result = ""
    @State private var failed = false

    private func field(_ name: String, _ fallback: String = "") -> Binding<String> {
        Binding(get: {
            let value = draft[name] ?? settings[name]
            if let number = value as? NSNumber { return number.stringValue }
            return value as? String ?? fallback
        }, set: { value in
            let original = (settings[name] as? NSNumber)?.stringValue ?? settings[name] as? String ?? fallback
            edits.values[name] = value == original ? nil : value
            if name == "commandai:engine" {
                edits.values["commandai:model"] = value == original ? nil : ""
                edits.values["commandai:baseurl"] = value == original ? nil : ""
            }
            if name == "commandai:engine" || name == "commandai:baseurl" {
                key = ""
                models = []
            }
            result = ""
        })
    }

    private func check(_ name: String, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { (draft[name] ?? settings[name]) as? Bool ?? fallback },
                set: {
                    let original = settings[name] as? Bool ?? fallback
                    edits.values[name] = $0 == original ? nil : $0
                    result = ""
                })
    }

    private var engine: String { field("commandai:engine").wrappedValue }
    private var engines: [ToolData] { ai["engines"] as? [ToolData] ?? [] }
    private var info: ToolData { engines.first { $0["id"] as? String == engine } ?? [:] }
    private var endpointEdited: Bool { draft["commandai:engine"] != nil || draft["commandai:baseurl"] != nil }

    private let categories = [
        ("Workspace", "square.stack.3d.up"), ("Terminal", "terminal"), ("Files", "folder"),
        ("Browser", "globe"), ("Command AI", "sparkles"), ("Configuration", "doc.text")
    ]

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 580
            HStack(alignment: .top, spacing: compact ? 8 : 20) {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(categories.indices, id: \.self) { i in
                            category(categories[i].0, categories[i].1, compact: compact)
                        }
                    }
                }.frame(width: compact ? 34 : 146)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(tab).font(.title3.weight(.semibold))
                            switch tab {
                            case "Workspace": workspace
                            case "Files": files
                            case "Browser": browser
                            case "Command AI": commandAI
                            case "Configuration": configuration
                            default: terminal
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                        .padding(.bottom, 8)
                        .disabled(!ready || busy || reverting)
                    }.id(tab)
                    if !result.isEmpty {
                        Text(result).font(.callout).textSelection(.enabled)
                            .foregroundColor(failed ? .red : .secondary)
                    }
                    Divider()
                    footer(compact: compact).padding(.trailing, 8)
                }
            }.frame(maxWidth: 925).frame(maxWidth: .infinity)
        }
        .task(id: edits.applying) {
            guard !ready, !busy, !edits.applying else { return }
            tab = ctx.meta["file"] as? String == "commandai" ? "Command AI" : edits.category
            reload()
        }
        .onAppear {
            if isPage, let window = ctx.anchor?.window,
               let page = ToolPanels.shared.surface(in: window)?.current, page.title == "Settings" {
                page.onEscape = {
                    if reverting { reverting = false; return true }
                    if choices != nil { choices = nil; return true }
                    return false
                }
            }
        }
    }

    private func footer(compact: Bool) -> some View {
        HStack(spacing: 8) {
            if reverting {
                Text("Discard edits?").font(.callout)
                Spacer(minLength: 0)
                Button("Cancel") { reverting = false }
                Button("Discard", role: .destructive) {
                    reverting = false
                    edits.discard()
                    key = ""
                    models = []
                    reload()
                }
            } else {
                if busy || edits.applying { ProgressView().controlSize(.small) }
                else if hasChanges {
                    Label(compact ? "Draft" : "Unapplied changes", systemImage: "pencil")
                        .font(.callout).foregroundStyle(.secondary)
                        .help(isPage ? "Kept in this workspace until the window closes." : "Apply to save these changes.")
                }
                Spacer(minLength: 0)
                Button(canRevert ? "Revert" : "Reload") {
                    if canRevert { reverting = true; result = ""; choices = nil }
                    else { reload() }
                }.disabled(busy || edits.applying)
                Button("Apply", action: apply).buttonStyle(.borderedProminent)
                    .disabled(busy || edits.applying || !hasChanges || !ready)
            }
        }
    }

    private func category(_ name: String, _ symbol: String, compact: Bool) -> some View {
        Button {
            choices = nil
            edits.category = name
            tab = name
            if tab == "Command AI", ai.isEmpty { perform { try await loadStatus() } }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundColor(.accentColor).frame(width: 16)
                if !compact {
                    Text(name).fontWeight(tab == name ? .semibold : .regular)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 33, alignment: compact ? .center : .leading)
            .padding(.horizontal, compact ? 0 : 9)
            .background(tab == name ? Color.accentColor.opacity(0.16) : .clear)
            .cornerRadius(7).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
        .accessibilityAddTraits(tab == name ? [.isSelected] : [])
        .disabled(busy || edits.applying || reverting)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12, content: content)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: Chrome.panel))
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: Chrome.line), lineWidth: 1))
        }
    }

    private func switchRow(_ title: String, _ name: String, _ fallback: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: check(name, fallback)).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func numeric(_ title: String, _ name: String, _ fallback: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, text: field(name), prompt: Text(fallback))
                .multilineTextAlignment(.trailing).frame(width: 68)
        }
    }

    private func input(_ title: String, _ name: String, _ prompt: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextField(title, text: field(name), prompt: Text(prompt))
        }
    }

    private func options(_ label: String, _ key: String, _ fallback: String, _ options: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            Picker(label, selection: field(key, fallback)) {
                ForEach(options.indices, id: \.self) { i in Text(options[i].1).tag(options[i].0) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }
    }

    @ViewBuilder private var workspace: some View {
        card("Appearance") {
            options("Theme", "app:theme", "dark", [("dark", "Dark"), ("light", "Light"), ("system", "System")])
            options("App icon", "app:icon", "default", [("default", "Default"), ("black", "Black"), ("white", "White")])
            options("Tab bar", "app:tabbar", "top", [("top", "Top"), ("left", "Left")])
            switchRow("Hide tab bar", "app:hidetabbar", false)
            switchRow("Hide both sidebars", "app:hidesidebar", false)
            if workspaceID != nil {
                let hidden = check("app:hidesidebar", false).wrappedValue
                HStack {
                    Text("Show widgets bar in this workspace")
                    Spacer()
                    Toggle("Widgets bar", isOn: Binding(get: { !hidden && (edits.widgets ?? widgets) },
                                                        set: { edits.widgets = $0 == widgets ? nil : $0 }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }.disabled(hidden)
            }
            numeric("Gap between panes", "window:tilegapsize", "6")
        }
        card("Windows and tabs") {
            switchRow("Restore the last window after closing it", "window:savelastwindow", false)
                .help("If disabled, closing the last window discards its unnamed workspace.")
            switchRow("Confirm before closing running work or unsaved tabs", "window:confirmclose", false)
            switchRow("Always confirm before closing a tab", "tab:confirmclose", false)
            switchRow("Confirm before quitting with running commands", "app:confirmquit", true)
            numeric("Cached tabs per window", "window:maxtabcachesize", "10")
            Text("A lower limit releases idle terminal views sooner. Shells keep running. Active work and tools can exceed this limit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        card("Software updates") {
            switchRow("Check for stable releases automatically", "autoupdate:enabled", false)
            Text("GenieTerm Native verifies the ZIP you download. You install it manually.").font(.caption).foregroundStyle(.secondary)
            Button("Check for Updates…") {
                if let window = ctx.anchor?.window as? WorkspaceWindow { NativeUpdater.shared.show(in: window.host) }
            }
        }
    }

    @ViewBuilder private var terminal: some View {
        card("Appearance") {
            SettingsChoices(expandedTitle: $choices, title: "Terminal theme", options: [("", "Native default")] + themes.map { ($0, $0) },
                            selection: field("term:theme"))
            input("Font family", "term:fontfamily", "System monospace")
            numeric("Font size", "term:fontsize", "14")
            options("Presentation", "term:presentation", "semantic", [("semantic", "Markers"), ("classic", "Classic")])
            options("Cursor", "term:cursor", "block", [("block", "Block"), ("bar", "Bar"), ("underline", "Underline")])
            switchRow("Blink cursor", "term:cursorblink", false)
            Text("A connection or an individual block can override these defaults.").font(.caption).foregroundStyle(.secondary)
        }
        card("Shell") {
            HStack(alignment: .bottom) {
                input("Local shell", "term:localshellpath", "Login shell")
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(fileURLWithPath: "/bin")
                    if panel.runModal() == .OK, let path = panel.url?.path { field("term:localshellpath").wrappedValue = path }
                }
            }
            Text("Shell changes apply to new local sessions.").font(.caption).foregroundStyle(.secondary)
            numeric("Scrollback lines", "term:scrollback", "2000")
            switchRow("Command AI and completions", "term:commandcomposer", false)
            switchRow("Use Option as Meta", "term:macoptionismeta", false)
            switchRow("Shift-Return inserts a newline", "term:shiftenternewline", true)
        }
        card("Clipboard") {
            options("Allow shells to copy via OSC 52", "term:osc52", "always", [("always", "Always"), ("focus", "Focused only")])
            switchRow("Copy text on selection", "term:copyonselect", true)
            switchRow("Trim trailing whitespace when copying", "term:trimtrailingwhitespace", true)
            switchRow("Paste on right click", "app:rightclickpaste", false)
            switchRow("Allow bracketed paste", "term:allowbracketedpaste", true)
                .help("Lets supported programs distinguish pasted text from typed keys.")
        }
        card("Remote sessions and notifications") {
            switchRow("Keep new SSH shells across disconnects", "term:durable", true)
                .help("Requires the GenieTerm helper on the remote host.")
            switchRow("Offer port forwarding for remote links", "term:forwardoffer", true)
            switchRow("Sound the terminal bell", "term:bellsound", false)
            switchRow("Signal a bell in the Dock when inactive", "term:bellindicator", true)
            numeric("Notify after (seconds, 0 disables)", "term:notifyafter", "10")
        }
    }

    @ViewBuilder private var files: some View {
        card("File browser") {
            switchRow("Show hidden files", "preview:showhiddenfiles", true)
            options("Sort new folders by", "preview:defaultsort", "name", [("name", "Name"), ("modtime", "Last modified")])
        }
        card("Editor") {
            numeric("Font size", "editor:fontsize", "13")
            switchRow("Wrap long lines", "editor:wordwrap", false)
            switchRow("Show a minimap in the advanced editor", "editor:minimapenabled", false)
            switchRow("Pin scope headings in the advanced editor", "editor:stickyscrollenabled", false)
        }
    }

    private var browser: some View {
        card("Web browsing") {
            input("Home address", "web:defaulturl")
            input("Search address", "web:defaultsearch", "https://www.google.com/search?q={query}")
            Text("Use {query} for the search terms.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var commandAI: some View {
        card("Provider") {
            SettingsChoices(expandedTitle: $choices, title: "Engine",
                            options: [("", "Choose engine")] + engines.map { ($0["id"] as? String ?? "", $0["label"] as? String ?? "") },
                            selection: field("commandai:engine"))
            if !engine.isEmpty {
                if ["openai", "anthropic", "ollama"].contains(engine) {
                    input("Base URL", "commandai:baseurl", info["baseurl"] as? String ?? "Default endpoint")
                }
                if endpointEdited {
                    Text("Apply the engine and endpoint before configuring its key or fetching models.").font(.caption)
                } else {
                    Text(info["detail"] as? String ?? (info["signedin"] as? Bool == true ? "Ready" : "Unavailable"))
                        .foregroundColor(.secondary)
                    if let fix = info["fixcommand"] as? String, !fix.isEmpty {
                        Text(fix).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    if info["needskey"] as? Bool == true { apiKey }
                }
            }
            Button("Check Engines") { perform { try await loadStatus(refresh: true) } }
        }
        if !engine.isEmpty {
            card("Model and context") {
                input("Model", "commandai:model", info["defaultmodel"] as? String ?? "Engine default")
                Button("Fetch Models", action: fetchModels).disabled(endpointEdited)
                if !models.isEmpty {
                    SettingsChoices(expandedTitle: $choices, title: "Available models", options: models.map { ($0, $0) }, selection: field("commandai:model"))
                }
                switchRow("Include recent terminal output", "commandai:includeoutput", true)
                switchRow("Suggest commands for natural-language shell errors", "commandai:inline", true)
            }
        }
    }

    @ViewBuilder private var apiKey: some View {
        let configured = info["haskey"] as? Bool == true
        SecureField("API key", text: $key, prompt: Text(configured ? "Key configured" : "Enter API key"))
        if !key.isEmpty {
            Text("Choose Store Key before closing Settings. The key is excluded from your draft.")
                .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Button("Store Key") { updateKey(remove: false) }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if configured {
                Button("Remove…") {
                    if confirmAction("Remove the saved key?", info["secretname"] as? String ?? engine) { updateKey(remove: true) }
                }
            }
        }
    }

    private var configuration: some View {
        card("Configuration files") {
            ForEach(["settings.json", "connections.json", "termthemes.json", "widgets.json"], id: \.self) { name in
                Button { openConfig(name) } label: { Label("Edit " + name, systemImage: "doc.text") }.buttonStyle(.link)
            }
            Divider()
            Button { openConfig(nil) } label: { Label("Browse folder", systemImage: "folder") }.buttonStyle(.link)
        }
    }

    private func openConfig(_ name: String?) {
        if canRevert {
            failed = true
            result = key.isEmpty ? "Apply or revert your edits before opening configuration files."
                : "Store or clear the API key in Command AI before opening configuration files."
            return
        }
        let path = name.map { ctx.client.configDirectory.appendingPathComponent($0) } ?? ctx.client.configDirectory
        close()
        ctx.open(FileLocation(path.path).block(edit: name != nil))
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        result = ""
        failed = false
        Task {
            defer { busy = false }
            do { try await action() }
            catch { result = error.localizedDescription; failed = true }
        }
    }

    private func config() async throws -> ToolData {
        guard let full = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData,
              let values = full["settings"] as? ToolData else { throw FileProblem("Cannot load settings.") }
        themes = ((full["termthemes"] as? ToolData) ?? [:]).keys.sorted()
        return values
    }

    private func reload() {
        let window = ctx.anchor?.window as? WorkspaceWindow
        workspaceID = window?.workspaceID
        widgets = window?.host.widgetsVisible ?? false
        perform {
            settings = try await config()
            if !ready && hasChanges { result = "Draft restored for this workspace." }
            ready = true
            ai = [:]
            if tab == "Command AI" { try await loadStatus() }
        }
    }

    private func apply() {
        guard !edits.applying, !busy else { return }
        edits.applying = true
        perform {
            defer { edits.applying = false }
            let changes = try SettingsEdits.values(draft)
            let changedEndpoint = endpointEdited
            if let workspaceID, let show = edits.widgets {
                _ = try await ctx.client.service("object", "UpdateObjectMeta",
                                                 ["workspace:" + workspaceID, ["layout:widgetsvisible": show]])
                widgets = show
                edits.widgets = nil
            }
            if changes.isEmpty { result = "Settings applied."; return }
            _ = try await ctx.client.rpc("setconfig", changes)
            // Config reloads through a file watcher. The secret name must refer to the
            // newly selected endpoint before we make key controls available again.
            let deadline = Date().addingTimeInterval(5)
            repeat {
                settings = try await config()
                let applied = changes.allSatisfy { name, expected in
                    if expected is NSNull { return settings[name] == nil || !name.hasPrefix("commandai:") }
                    if settings[name] == nil, let flag = expected as? Bool, !flag { return true }
                    return (expected as? NSObject)?.isEqual(settings[name]) == true
                }
                if applied { break }
                guard Date() < deadline else { throw FileProblem("The server has not reloaded these settings. Reload to check.") }
                try await Task.sleep(nanoseconds: 100_000_000)
            } while true
            edits.values = [:]
            if changedEndpoint { ai = [:]; key = "" }
            if tab == "Command AI" { try await loadStatus() }
            result = "Settings applied."
        }
    }

    private func loadStatus(refresh: Bool = false) async throws {
        ai = try await ctx.client.rpc("commandaistatus", ["refresh": refresh], timeoutMS: 20_000) as? ToolData ?? [:]
        models = info["models"] as? [String] ?? []
    }

    private func fetchModels() {
        perform {
            let request = ["engine": engine, "baseurl": field("commandai:baseurl").wrappedValue]
            let response = try await ctx.client.rpc("commandaimodels", request, timeoutMS: 15_000) as? ToolData
            if let error = response?["error"] as? String { throw FileProblem(error) }
            models = response?["models"] as? [String] ?? []
            if models.isEmpty { result = "No model list available. Enter a model name." }
        }
    }

    private func updateKey(remove: Bool) {
        perform {
            let endpoint = info["baseurl"] as? String
            let name = info["secretname"] as? String
            try await loadStatus()
            guard !endpointEdited, ai["engine"] as? String == engine,
                  let name, !name.isEmpty, name == info["secretname"] as? String,
                  endpoint == info["baseurl"] as? String else {
                key = ""
                throw FileProblem("Engine settings changed. Reload and check the endpoint.")
            }
            let value: Any = remove ? NSNull() as Any : key.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await ctx.client.rpc("setsecrets", [name: value])
            key = ""
            try await loadStatus(refresh: true)
            result = remove ? "Saved key removed." : "Key saved."
        }
    }
}

// The potentially long lists stay in the page. Short, fixed choices use segments.
@MainActor
private struct SettingsChoices: View {
    @Binding var expandedTitle: String?
    let title: String
    let options: [(String, String)]
    @Binding var selection: String
    private var expanded: Bool { expandedTitle == title }
    @State private var query = ""
    @State private var highlighted = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                query = ""
                highlighted = options.firstIndex { $0.0 == selection } ?? 0
                expandedTitle = expanded ? nil : title
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    Text(options.first { $0.0 == selection }?.1 ?? selection)
                        .foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption).foregroundColor(.accentColor)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                let rows = query.isEmpty ? options : options.filter { $0.1.localizedCaseInsensitiveContains(query) }
                PaletteSearch(query: $query, navigate: { direction in
                    if !rows.isEmpty { highlighted = (highlighted + rows.count + direction) % rows.count }
                }, run: {
                    if rows.indices.contains(highlighted) { select(rows[highlighted].0) }
                }, close: { expandedTitle = nil }, placeholder: "Filter options")
                    .frame(height: 26)
                if rows.isEmpty { Text("No matching options").foregroundStyle(.secondary) }
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(rows.indices, id: \.self) { i in
                                let (value, label) = rows[i]
                                Button { select(value) } label: {
                                    HStack {
                                        Text(label).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if value == selection { Image(systemName: "checkmark").foregroundColor(.accentColor) }
                                    }
                                    .padding(.horizontal, 8).frame(height: 27)
                                    .background(i == highlighted ? Color.accentColor.opacity(0.15) : .clear)
                                    .cornerRadius(5).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(label).id(i)
                                    .accessibilityAddTraits(value == selection ? [.isSelected] : [])
                            }
                        }
                    }
                    .onAppear { reader.scrollTo(highlighted) }
                    .onChange(of: query) { _ in highlighted = 0; reader.scrollTo(0) }
                    .onChange(of: highlighted) { reader.scrollTo($0) }
                }.frame(height: CGFloat(29 * min(rows.count, 6)))
            }
        }
    }

    private func select(_ value: String) {
        if selection != value { selection = value }
        expandedTitle = nil
    }
}
