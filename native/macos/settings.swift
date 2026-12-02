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

@MainActor
struct NativeSettings: View {
    let ctx: ToolContext
    @State private var tab = "Terminal"
    @State private var settings: ToolData = [:]
    @State private var draft: ToolData = [:]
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
            draft[name] = value
            if name == "commandai:engine" {
                draft["commandai:model"] = ""
                draft["commandai:baseurl"] = ""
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
                set: { draft[name] = $0; result = "" })
    }

    private var engine: String { field("commandai:engine").wrappedValue }
    private var engines: [ToolData] { ai["engines"] as? [ToolData] ?? [] }
    private var info: ToolData { engines.first { $0["id"] as? String == engine } ?? [:] }
    private var endpointEdited: Bool { draft["commandai:engine"] != nil || draft["commandai:baseurl"] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Settings", selection: $tab) {
                ForEach(["Workspace", "Terminal", "Files", "Browser", "Command AI"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                Form {
                    switch tab {
                    case "Workspace": workspace
                    case "Files": files
                    case "Browser": browser
                    case "Command AI": commandAI
                    default: terminal
                    }
                }
                .padding(.vertical, 10)
                .disabled(!ready || busy)
            }
            if !result.isEmpty {
                Text(result).font(.callout).textSelection(.enabled)
                    .foregroundColor(failed ? .red : .secondary)
            }
            Divider()
            HStack {
                Menu("Configuration Files") {
                    ForEach(["settings.json", "connections.json", "termthemes.json"], id: \.self) { name in
                        Button("Edit " + name) {
                            ctx.open(FileLocation(ctx.client.configDirectory.appendingPathComponent(name).path).block(edit: true))
                        }
                    }
                    Button("Browse Configuration Folder") { ctx.open(FileLocation(ctx.client.configDirectory.path).block()) }
                }.fixedSize()
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Reload", action: reload).disabled(busy)
                Button("Apply", action: apply).disabled(busy || draft.isEmpty || !ready)
            }
        }
        .task {
            if ctx.meta["file"] as? String == "commandai" { tab = "Command AI" }
            reload()
        }
        .onChange(of: tab) { selected in
            if selected == "Command AI", !busy, ai.isEmpty { perform { try await loadStatus() } }
        }
    }

    @ViewBuilder private var workspace: some View {
        Picker("Appearance", selection: field("app:theme", "dark")) {
            Text("Dark").tag("dark")
            Text("Light").tag("light")
        }
        Picker("App icon", selection: field("app:icon", "default")) {
            Text("Default").tag("default")
            Text("Black").tag("black")
            Text("White").tag("white")
        }
        Picker("Tab bar position", selection: field("app:tabbar", "top")) {
            Text("Top").tag("top")
            Text("Left").tag("left")
        }
        Toggle("Hide the tab bar", isOn: check("app:hidetabbar", false))
        Toggle("Restore the last window after closing it", isOn: check("window:savelastwindow", false))
            .help("If disabled, closing the last window discards its unnamed workspace.")
        TextField("Gap between panes", text: field("window:tilegapsize"), prompt: Text("3"))
        TextField("Cached tabs per window", text: field("window:maxtabcachesize"), prompt: Text("10"))
        Text("A lower limit releases idle terminal views sooner. Shells keep running. Active work and tools can exceed this limit.")
            .font(.caption).foregroundColor(.secondary)
        Toggle("Confirm before closing running work or unsaved tabs", isOn: check("window:confirmclose", false))
        Toggle("Always confirm before closing a tab", isOn: check("tab:confirmclose", false))
        Toggle("Confirm before quitting with running commands", isOn: check("app:confirmquit", true))
    }

    @ViewBuilder private var terminal: some View {
        Text("Terminal settings can be overridden by a connection or an individual block.")
            .font(.caption).foregroundColor(.secondary)
        HStack {
            TextField("Local shell", text: field("term:localshellpath"), prompt: Text("Login shell"))
            Button("Browse…") {
                let panel = NSOpenPanel()
                panel.directoryURL = URL(fileURLWithPath: "/bin")
                if panel.runModal() == .OK, let path = panel.url?.path { draft["term:localshellpath"] = path }
            }
        }
        Text("Shell changes apply to new local sessions.").font(.caption).foregroundColor(.secondary)
        TextField("Font family", text: field("term:fontfamily"), prompt: Text("System monospace"))
        TextField("Font size", text: field("term:fontsize"), prompt: Text("14"))
        Picker("Terminal theme", selection: field("term:theme")) {
            Text("Native default").tag("")
            ForEach(themes, id: \.self) { Text($0) }
        }
        Picker("Presentation", selection: field("term:presentation", "semantic")) {
            Text("Show command markers").tag("semantic")
            Text("Classic").tag("classic")
        }
        TextField("Scrollback lines", text: field("term:scrollback"), prompt: Text("2000"))
        Toggle("Suggest completions while typing", isOn: check("term:commandcomposer", false))
        DisclosureGroup("Input and clipboard") {
            Picker("Cursor", selection: field("term:cursor", "block")) {
                ForEach(["block", "bar", "underline"], id: \.self) { Text($0.capitalized) }
            }
            Picker("Allow shells to copy via OSC 52", selection: field("term:osc52", "always")) {
                Text("Always").tag("always")
                Text("Focused terminal").tag("focus")
            }
            Toggle("Blink the cursor", isOn: check("term:cursorblink", false))
            Toggle("Copy text on selection", isOn: check("term:copyonselect", true))
            Toggle("Trim trailing whitespace when copying", isOn: check("term:trimtrailingwhitespace", true))
            Toggle("Paste on right click", isOn: check("app:rightclickpaste", false))
            Toggle("Allow bracketed paste", isOn: check("term:allowbracketedpaste", true))
                .help("Lets supported programs distinguish pasted text from typed keys.")
            Toggle("Use Option as Meta", isOn: check("term:macoptionismeta", false))
            Toggle("Shift-Return inserts a newline", isOn: check("term:shiftenternewline", true))
        }
        DisclosureGroup("Remote sessions and notifications") {
            Toggle("Keep new SSH shells across disconnects", isOn: check("term:durable", true))
                .help("Requires the GenieTerm helper on the remote host.")
            Toggle("Offer port forwarding for remote links", isOn: check("term:forwardoffer", true))
            Toggle("Sound the terminal bell", isOn: check("term:bellsound", false))
            Toggle("Signal a bell in the Dock when inactive", isOn: check("term:bellindicator", true))
            TextField("Notify after (seconds, 0 disables)", text: field("term:notifyafter"), prompt: Text("10"))
        }
    }

    @ViewBuilder private var files: some View {
        Toggle("Show hidden files", isOn: check("preview:showhiddenfiles", true))
        Picker("Sort new folders by", selection: field("preview:defaultsort", "name")) {
            Text("Name").tag("name")
            Text("Last modified").tag("modtime")
        }
        TextField("Editor font size", text: field("editor:fontsize"), prompt: Text("13"))
        Toggle("Wrap long lines", isOn: check("editor:wordwrap", false))
        Toggle("Show a minimap in the advanced editor", isOn: check("editor:minimapenabled", false))
        Toggle("Pin scope headings in the advanced editor", isOn: check("editor:stickyscrollenabled", false))
    }

    @ViewBuilder private var browser: some View {
        TextField("Home address", text: field("web:defaulturl"))
        TextField("Search address", text: field("web:defaultsearch"), prompt: Text("https://www.google.com/search?q={query}"))
        Text("Use {query} for the search terms.").font(.caption).foregroundColor(.secondary)
    }

    @ViewBuilder private var commandAI: some View {
        Picker("Engine", selection: field("commandai:engine")) {
            Text("Choose an engine").tag("")
            ForEach(engines.indices, id: \.self) { i in
                Text(engines[i]["label"] as? String ?? "").tag(engines[i]["id"] as? String ?? "")
            }
        }
        if !engine.isEmpty {
            if ["openai", "anthropic", "ollama"].contains(engine) {
                TextField("Base URL", text: field("commandai:baseurl"), prompt: Text(info["baseurl"] as? String ?? "Default endpoint"))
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
            HStack {
                TextField("Model", text: field("commandai:model"), prompt: Text(info["defaultmodel"] as? String ?? "Engine default"))
                if !models.isEmpty {
                    Menu("Select") {
                        ForEach(models, id: \.self) { model in Button(model) { draft["commandai:model"] = model } }
                    }.fixedSize()
                }
                Button("Fetch Models", action: fetchModels).disabled(endpointEdited)
            }
            Toggle("Include recent terminal output", isOn: check("commandai:includeoutput", true))
            Toggle("Suggest commands for natural-language shell errors", isOn: check("commandai:inline", true))
        }
        Button("Check Engines") { perform { try await loadStatus(refresh: true) } }
    }

    @ViewBuilder private var apiKey: some View {
        let configured = info["haskey"] as? Bool == true
        HStack {
            SecureField("API key", text: $key, prompt: Text(configured ? "Key configured" : "Enter key"))
            Button("Store Key") { updateKey(remove: false) }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if configured {
                Button("Remove…") {
                    if confirmAction("Remove the saved key?", info["secretname"] as? String ?? engine) { updateKey(remove: true) }
                }
            }
        }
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
        if (!draft.isEmpty || !key.isEmpty) && !confirmAction("Discard unapplied settings?", "Reload the saved configuration.") { return }
        perform {
            settings = try await config()
            draft = [:]
            key = ""
            ready = true
            ai = [:]
            if tab == "Command AI" { try await loadStatus() }
        }
    }

    private func apply() {
        perform {
            let changes = try SettingsEdits.values(draft)
            let changedEndpoint = endpointEdited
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
            draft = [:]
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
