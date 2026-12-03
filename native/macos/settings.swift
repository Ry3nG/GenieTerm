// Copyright 2026, GenieTerm. Apache-2.0.

import SwiftUI

struct SettingsEdits {
    static func format(_ name: String, _ value: Any?) -> String {
        guard let number = value as? NSNumber else { return value as? String ?? "" }
        if let integer = Int(exactly: number.doubleValue) {
            return name == "term:lineheight" ? "\(integer).0" : String(integer)
        }
        return number.stringValue
    }

    static func validEndpoint(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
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
            case "term:lineheight":
                guard let scale = Double(text), scale.isFinite, (0.85...2.2).contains(scale) else {
                    throw FileProblem("Use a line height from 0.85 to 2.2.")
                }
                result[key] = scale
            case "term:scrollback":
                guard let lines = Int(text), (0...100_000).contains(lines) else {
                    throw FileProblem("Use 0 to 100,000 lines of scrollback.")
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
            case "commandai:baseurl", "web:defaulturl":
                guard validEndpoint(text) else { throw FileProblem("Enter an HTTP or HTTPS address without credentials.") }
            case "web:defaultsearch":
                guard text.contains("{query}") else {
                    throw FileProblem("The search address must contain {query}.")
                }
                guard validEndpoint(text.replacingOccurrences(of: "{query}", with: "example")) else {
                    throw FileProblem("Enter an HTTP or HTTPS search address without credentials.")
                }
            default: break
            }
        }
        return result
    }
}

@MainActor
final class SettingsDraft: ObservableObject {
    var category = "Terminal"
    var saveTask: Task<Void, Never>?
    private var pending: [String: (id: UUID, value: Any)] = [:]

    func beginSave(_ changes: ToolData) -> UUID {
        let id = UUID()
        for (key, value) in changes { pending[key] = (id, value) }
        return id
    }

    func finishSave(_ id: UUID) {
        pending = pending.filter { $0.value.id != id }
    }

    func displaying(_ saved: ToolData) -> ToolData {
        var values = saved
        for (key, edit) in pending {
            values[key] = edit.value is NSNull ? nil : edit.value
        }
        return values
    }
}

@MainActor
struct NativeSettings: View {
    let ctx: ToolContext
    let close: () -> Void
    private let isPage: Bool
    @StateObject private var state: SettingsDraft

    init(ctx: ToolContext, close: (() -> Void)? = nil) {
        self.ctx = ctx
        self.close = close ?? {}
        isPage = close != nil
        let window = ctx.anchor?.window as? WorkspaceWindow
        let retained = close == nil ? nil : window?.settingsDraft()
        _state = StateObject(wrappedValue: retained ?? SettingsDraft())
    }

    @State private var tab = "Terminal"
    @State private var settings: ToolData = [:]
    @State private var textFields: [String: String] = [:]
    @State private var dirtyTextFields: Set<String> = []
    @State private var workspaceID: String?
    @State private var widgets = false
    @State private var themeOptions: [GTPopupOption] = []
    @State private var ai: ToolData = [:]
    @State private var models: [String] = []
    @State private var key = ""
    @State private var busy = false
    @State private var ready = false
    @State private var result = ""
    @State private var failed = false
    @State private var hoveredCategory: String?
    @State private var hoveredConfig: String?
    @State private var observer: UUID?

    private let categories = [
        ("Workspace", "square.stack.3d.up"),
        ("Terminal", "terminal"),
        ("Files", "folder"),
        ("Browser", "globe"),
        ("Command AI", "sparkles"),
        ("Configuration", "doc.text")
    ]

    private var engine: String { settings["commandai:engine"] as? String ?? "" }
    private var engines: [ToolData] { ai["engines"] as? [ToolData] ?? [] }
    private var info: ToolData { engines.first { $0["id"] as? String == engine } ?? [:] }

    // MARK: - Bindings (macOS native instant-apply)

    private func boolBinding(_ name: String, _ fallback: Bool) -> Binding<Bool> {
        Binding(
            get: { settings[name] as? Bool ?? fallback },
            set: { newValue in
                guard (settings[name] as? Bool ?? fallback) != newValue else { return }
                settings[name] = newValue
                save([name: newValue])
            }
        )
    }

    private func choiceBinding(_ name: String, _ fallback: String = "") -> Binding<String> {
        Binding(
            get: { settings[name] as? String ?? fallback },
            set: { newValue in
                let current = settings[name] as? String ?? fallback
                guard current != newValue else { return }
                settings[name] = newValue.isEmpty ? nil : newValue
                var patch: ToolData = [name: newValue.isEmpty ? NSNull() as Any : newValue]
                if name == "commandai:engine" {
                    settings["commandai:model"] = nil
                    settings["commandai:baseurl"] = nil
                    textFields["commandai:model"] = ""
                    textFields["commandai:baseurl"] = ""
                    dirtyTextFields.remove("commandai:model")
                    dirtyTextFields.remove("commandai:baseurl")
                    patch["commandai:model"] = NSNull()
                    patch["commandai:baseurl"] = NSNull()
                    key = ""
                    models = []
                }
                save(patch, refreshAI: name == "commandai:engine")
            }
        )
    }

    private func textBinding(_ name: String) -> Binding<String> {
        Binding(
            get: { textFields[name] ?? formattedSetting(name) },
            set: { value in
                textFields[name] = value
                if value == formattedSetting(name) {
                    dirtyTextFields.remove(name)
                } else {
                    dirtyTextFields.insert(name)
                }
                if failed { result = ""; failed = false }
            }
        )
    }

    private func formattedSetting(_ name: String) -> String {
        SettingsEdits.format(name, settings[name])
    }

    private func commitText(_ name: String, refreshAI: Bool = false) {
        let raw = textFields[name] ?? formattedSetting(name)
        let current = formattedSetting(name)
        if raw.trimmingCharacters(in: .whitespacesAndNewlines) == current.trimmingCharacters(in: .whitespacesAndNewlines) {
            dirtyTextFields.remove(name)
            textFields[name] = current
            return
        }
        do {
            let validated = try SettingsEdits.values([name: raw])
            if let value = validated[name] {
                settings[name] = value is NSNull ? nil : value
            }
            dirtyTextFields.remove(name)
            textFields[name] = formattedSetting(name)
            save(validated, refreshAI: refreshAI)
        } catch {
            result = error.localizedDescription
            failed = true
        }
    }

    private func stepNumeric(_ name: String, fallback: Double, delta: Double, min low: Double, max high: Double, integer: Bool = false) {
        let current = (settings[name] as? NSNumber)?.doubleValue ?? Double(textFields[name] ?? "") ?? fallback
        let next = Swift.min(high, Swift.max(low, ((current + delta) * 100).rounded() / 100))
        guard abs(next - current) > 1e-6 else { return }
        let value: Any = integer ? Int(next.rounded()) : next
        settings[name] = value
        dirtyTextFields.remove(name)
        textFields[name] = formattedSetting(name)
        save([name: value])
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 600
            HStack(alignment: .top, spacing: compact ? 10 : 20) {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(categories.indices, id: \.self) { i in
                            categoryRow(categories[i].0, categories[i].1, compact: compact)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(width: compact ? 38 : 156)

                Color(nsColor: Chrome.subtleLine).frame(width: 1)

                VStack(alignment: .leading, spacing: 10) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Text(tab)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(Color(nsColor: Chrome.text))
                            switch tab {
                            case "Workspace": workspaceSection
                            case "Files": filesSection
                            case "Browser": browserSection
                            case "Command AI": commandAISection
                            case "Configuration": configurationSection
                            default: terminalSection
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                        .padding(.bottom, 12)
                        .disabled(!ready)
                    }
                    .id(tab)

                    if !result.isEmpty || busy {
                        HStack(spacing: 8) {
                            if busy { GTSpinner(size: 12) }
                            if !result.isEmpty {
                                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(failed ? .red : .green)
                                Text(result)
                                    .font(.system(size: 12))
                                    .foregroundColor(failed ? .red : Color(nsColor: Chrome.secondary))
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                            if !result.isEmpty {
                                GTIconButton(symbol: "xmark", label: "Dismiss", size: 22, symbolSize: 10) {
                                    result = ""; failed = false
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(failed ? Color.red.opacity(0.1) : Color(nsColor: Chrome.panel)))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(failed ? Color.red.opacity(0.35) : Color(nsColor: Chrome.line), lineWidth: 1))
                        .padding(.trailing, 8)
                    }
                }
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .task {
            tab = ctx.meta["file"] as? String == "commandai" ? "Command AI" : state.category
            await reload()
        }
        .onAppear {
            if observer == nil {
                observer = ctx.client.observe("config") { event in
                    guard let full = event["data"] as? ToolData,
                          let fullConfig = full["fullconfig"] as? ToolData else { return }
                    applyFullConfig(fullConfig)
                }
            }
        }
        .onDisappear {
            if let observer {
                ctx.client.removeObserver(observer)
                self.observer = nil
            }
        }
    }

    // MARK: - Sidebar & Card Primitives

    private func categoryRow(_ name: String, _ symbol: String, compact: Bool) -> some View {
        let selected = tab == name
        return Button {
            state.category = name
            tab = name
            result = ""
            failed = false
            if tab == "Command AI", ai.isEmpty {
                perform { try await loadStatus() }
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(nsColor: selected ? Chrome.accent : Chrome.secondary))
                    .frame(width: 17)
                if !compact {
                    Text(name)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundColor(Color(nsColor: selected ? Chrome.text : Chrome.secondary))
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: compact ? .center : .leading)
            .padding(.horizontal, compact ? 0 : 10)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color(nsColor: Chrome.accent).opacity(0.14)
                      : (hoveredCategory == name ? Color(nsColor: Chrome.hover) : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .onHover { inside in
            if inside { hoveredCategory = name } else if hoveredCategory == name { hoveredCategory = nil }
        }
    }

    private func section<Content: View>(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(nsColor: Chrome.secondary))
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: Chrome.panel)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
                    .padding(.leading, 2)
            }
        }
    }

    private var rowDivider: some View {
        Color(nsColor: Chrome.subtleLine).frame(height: 1).padding(.leading, 14)
    }

    private func row<Control: View>(_ title: String, subtitle: String? = nil, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(Color(nsColor: Chrome.text))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 42)
    }

    private func switchRow(_ title: String, _ name: String, _ fallback: Bool, subtitle: String? = nil) -> some View {
        row(title, subtitle: subtitle) {
            Toggle(title, isOn: boolBinding(name, fallback))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private func segmentedRow(_ title: String, _ key: String, _ fallback: String, _ options: [(String, String)], subtitle: String? = nil) -> some View {
        row(title, subtitle: subtitle) {
            GTSegmentedControl(options: options, selection: choiceBinding(key, fallback))
        }
    }

    private func numericRow(_ title: String, _ name: String, _ fallback: String, width: CGFloat = 78, subtitle: String? = nil) -> some View {
        row(title, subtitle: subtitle) {
            GTTextField(placeholder: fallback, text: textBinding(name), alignment: .trailing, monospaced: true, accessibility: title) {
                commitText(name)
            }
            .frame(width: width)
        }
    }

    private func stepperRow(_ title: String, _ name: String, fallback: Double, step: Double, min low: Double, max high: Double, integer: Bool = false) -> some View {
        let placeholder = integer ? String(Int(fallback)) : String(format: "%.1f", fallback)
        return row(title) {
            HStack(spacing: 4) {
                GTIconButton(symbol: "minus", label: "Decrease \(title)", size: 26, symbolSize: 10.5) {
                    stepNumeric(name, fallback: fallback, delta: -step, min: low, max: high, integer: integer)
                }
                GTTextField(placeholder: placeholder, text: textBinding(name), alignment: .center, monospaced: true, accessibility: title) {
                    commitText(name)
                }
                .frame(width: 56)
                GTIconButton(symbol: "plus", label: "Increase \(title)", size: 26, symbolSize: 10.5) {
                    stepNumeric(name, fallback: fallback, delta: step, min: low, max: high, integer: integer)
                }
            }
        }
    }

    private func textRow(_ title: String, _ name: String, prompt: String = "", monospaced: Bool = false, width: CGFloat = 240, refreshAI: Bool = false) -> some View {
        row(title) {
            GTTextField(placeholder: prompt, text: textBinding(name), monospaced: monospaced, accessibility: title) {
                commitText(name, refreshAI: refreshAI)
            }
            .frame(width: width)
        }
    }

    // MARK: - Categories

    @ViewBuilder private var workspaceSection: some View {
        let sidebarsHidden = settings["app:hidesidebar"] as? Bool ?? false
        section("Appearance") {
            segmentedRow("Theme", "app:theme", "dark", [("dark", "Dark"), ("light", "Light"), ("system", "System")])
            rowDivider
            segmentedRow("App icon", "app:icon", "default", [("default", "Default"), ("black", "Black"), ("white", "White")])
            rowDivider
            segmentedRow("Tab bar", "app:tabbar", "top", [("top", "Top"), ("left", "Left")],
                         subtitle: sidebarsHidden ? "Unavailable while sidebars are hidden." : nil)
                .disabled(sidebarsHidden)
                .opacity(sidebarsHidden ? 0.55 : 1)
            rowDivider
            switchRow("Hide tab bar", "app:hidetabbar", false)
            rowDivider
            switchRow("Hide both sidebars", "app:hidesidebar", false)
            if workspaceID != nil {
                rowDivider
                row("Widgets bar") {
                    Toggle("Widgets bar", isOn: Binding(
                        get: { !sidebarsHidden && widgets },
                        set: { show in
                            guard let workspaceID, widgets != show else { return }
                            widgets = show
                            perform {
                                _ = try await ctx.client.service("object", "UpdateObjectMeta",
                                                                 ["workspace:" + workspaceID, ["layout:widgetsvisible": show]])
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .disabled(sidebarsHidden)
                .opacity(sidebarsHidden ? 0.55 : 1)
            }
            rowDivider
            stepperRow("Gap between panes", "window:tilegapsize", fallback: 3, step: 1, min: 0, max: 32, integer: true)
        }

        section("Windows & Tabs", footer: "Lower tab cache limits release idle terminal views sooner while keeping shells running.") {
            switchRow("Restore last window on reopen", "window:savelastwindow", true)
            rowDivider
            switchRow("Confirm closing running panes", "window:confirmclose", true)
            rowDivider
            switchRow("Always confirm closing a tab", "tab:confirmclose", false)
            rowDivider
            switchRow("Confirm quitting with running commands", "app:confirmquit", true)
            rowDivider
            numericRow("Cached tabs per window", "window:maxtabcachesize", "10")
        }

        section("Software Updates") {
            switchRow("Check for stable releases automatically", "autoupdate:enabled", true)
            rowDivider
            row("Manual check", subtitle: "Downloads are SHA-256 verified before you install.") {
                Button("Check for Updates…") {
                    if let window = ctx.anchor?.window as? WorkspaceWindow { NativeUpdater.shared.show(in: window.host) }
                }
                .buttonStyle(.gtSecondary)
            }
        }
    }

    @ViewBuilder private var terminalSection: some View {
        section("Appearance", footer: "Connections and individual blocks can override these defaults.") {
            row("Terminal theme") {
                GTPopupPicker(title: "Terminal theme", options: themeOptions, selection: choiceBinding("term:theme", ""), placeholder: "Native Default")
            }
            rowDivider
            textRow("Font family", "term:fontfamily", prompt: "System monospace", monospaced: true, width: 230)
            rowDivider
            stepperRow("Font size", "term:fontsize", fallback: 14, step: 1, min: 8, max: 48, integer: true)
            rowDivider
            stepperRow("Line height", "term:lineheight", fallback: 1.0, step: 0.05, min: 0.85, max: 2.2)
            rowDivider
            switchRow("Font ligatures", "term:ligatures", false)
            rowDivider
            segmentedRow("Presentation", "term:presentation", "semantic", [("semantic", "Markers"), ("classic", "Classic")])
            rowDivider
            segmentedRow("Cursor", "term:cursor", "block", [("block", "Block"), ("bar", "Bar"), ("underline", "Underline")])
            rowDivider
            switchRow("Blink cursor", "term:cursorblink", false)
        }

        section("Shell", footer: "Shell changes apply to new local sessions.") {
            row("Local shell") {
                HStack(spacing: 6) {
                    GTTextField(placeholder: "Login shell", text: textBinding("term:localshellpath"), monospaced: true, accessibility: "Local shell") {
                        commitText("term:localshellpath")
                    }
                    .frame(width: 190)
                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.directoryURL = URL(fileURLWithPath: "/bin")
                        if panel.runModal() == .OK, let path = panel.url?.path {
                            textFields["term:localshellpath"] = path
                            commitText("term:localshellpath")
                        }
                    }
                    .buttonStyle(.gtSecondary)
                }
            }
            rowDivider
            numericRow("Scrollback lines", "term:scrollback", "10000", width: 88)
            rowDivider
            switchRow("Command AI and completions", "term:commandcomposer", true)
            rowDivider
            switchRow("Use Option as Meta", "term:macoptionismeta", false)
            rowDivider
            switchRow("Shift-Return inserts a newline", "term:shiftenternewline", true)
        }

        section("Clipboard") {
            segmentedRow("Allow shells to copy via OSC 52", "term:osc52", "always", [("always", "Always"), ("focus", "Focused only")])
            rowDivider
            switchRow("Copy text on selection", "term:copyonselect", true)
            rowDivider
            switchRow("Trim trailing whitespace on copy", "term:trimtrailingwhitespace", true)
            rowDivider
            switchRow("Paste on right click", "app:rightclickpaste", true)
            rowDivider
            switchRow("Allow bracketed paste", "term:allowbracketedpaste", true)
        }

        section("Remote Sessions & Notifications") {
            switchRow("Keep new SSH shells across disconnects", "term:durable", true, subtitle: "Requires the GenieTerm helper on the remote host.")
            rowDivider
            switchRow("Offer port forwarding for remote links", "term:forwardoffer", true)
            rowDivider
            switchRow("Sound the terminal bell", "term:bellsound", false)
            rowDivider
            switchRow("Signal bell in Dock when inactive", "term:bellindicator", true)
            rowDivider
            numericRow("Notify after (seconds)", "term:notifyafter", "10", subtitle: "Set to 0 to disable long-command notifications.")
        }
    }

    @ViewBuilder private var filesSection: some View {
        section("File Browser") {
            switchRow("Show hidden files", "preview:showhiddenfiles", true)
            rowDivider
            segmentedRow("Default sort order", "preview:defaultsort", "name", [("name", "Name"), ("modtime", "Modified")])
        }

        section("Editor") {
            stepperRow("Font size", "editor:fontsize", fallback: 13, step: 1, min: 8, max: 48, integer: true)
            rowDivider
            switchRow("Wrap long lines", "editor:wordwrap", false)
            rowDivider
            switchRow("Show minimap in advanced editor", "editor:minimapenabled", true)
            rowDivider
            switchRow("Pin scope headings in advanced editor", "editor:stickyscrollenabled", false)
        }
    }

    @ViewBuilder private var browserSection: some View {
        section("Web Browser", footer: "Use {query} where search terms should be inserted.") {
            textRow("Home address", "web:defaulturl", prompt: "https://github.com/Ry3nG/GenieTerm", width: 280)
            rowDivider
            textRow("Search address", "web:defaultsearch", prompt: "https://www.google.com/search?q={query}", width: 280)
        }
    }

    @ViewBuilder private var commandAISection: some View {
        let engineOptions = [GTPopupOption(value: "", label: "None")] + engines.map {
            GTPopupOption(value: $0["id"] as? String ?? "", label: $0["label"] as? String ?? "")
        }
        section("Provider") {
            row("Engine") {
                GTPopupPicker(title: "Engine", options: engineOptions, selection: choiceBinding("commandai:engine", ""), placeholder: "Choose engine", searchable: false)
            }
            if !engine.isEmpty {
                if ["openai", "anthropic", "ollama"].contains(engine) {
                    rowDivider
                    textRow("Base URL", "commandai:baseurl", prompt: info["baseurl"] as? String ?? "Default endpoint", width: 260, refreshAI: true)
                }
                rowDivider
                row("Status", subtitle: info["fixcommand"] as? String) {
                    let signedIn = info["signedin"] as? Bool == true
                    HStack(spacing: 6) {
                        Circle().fill(signedIn ? Color.green : Color.orange).frame(width: 7, height: 7)
                        Text(info["detail"] as? String ?? (signedIn ? "Ready" : "Unavailable"))
                            .font(.system(size: 12))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                            .lineLimit(2)
                    }
                }
                if info["needskey"] as? Bool == true {
                    rowDivider
                    apiKeyRow
                }
            }
            rowDivider
            row("Verify providers") {
                Button("Check Engines") { perform { try await loadStatus(refresh: true) } }
                    .buttonStyle(.gtSecondary)
                    .disabled(busy)
            }
        }

        if !engine.isEmpty {
            section("Model & Context") {
                textRow("Model", "commandai:model", prompt: info["defaultmodel"] as? String ?? "Engine default", monospaced: true, width: 230)
                rowDivider
                row("Model catalog") {
                    HStack(spacing: 8) {
                        if !models.isEmpty {
                            GTPopupPicker(title: "Available models",
                                          options: models.map { GTPopupOption(value: $0, label: $0) },
                                          selection: choiceBinding("commandai:model", ""),
                                          placeholder: "Pick model")
                        }
                        Button("Fetch Models", action: fetchModels)
                            .buttonStyle(.gtSecondary)
                            .disabled(busy)
                    }
                }
                rowDivider
                switchRow("Include recent terminal output", "commandai:includeoutput", true)
                rowDivider
                switchRow("Suggest fixes for shell errors", "commandai:inline", true)
            }
        }
    }

    @ViewBuilder private var apiKeyRow: some View {
        let configured = info["haskey"] as? Bool == true
        row("API key", subtitle: configured ? "Stored securely in Keychain." : nil) {
            HStack(spacing: 6) {
                GTSecureField(placeholder: configured ? "Key configured" : "Enter API key", text: $key) {
                    if !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { updateKey(remove: false) }
                }
                .frame(width: 180)
                Button("Save Key") { updateKey(remove: false) }
                    .buttonStyle(.gtPrimary)
                    .disabled(busy || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if configured {
                    Button("Remove…") {
                        if confirmAction("Remove the saved key?", info["secretname"] as? String ?? engine) { updateKey(remove: true) }
                    }
                    .buttonStyle(.gtDestructive)
                    .disabled(busy)
                }
            }
        }
    }

    private var configurationSection: some View {
        let files = ["settings.json", "connections.json", "termthemes.json", "widgets.json"]
        return section("Configuration Files") {
            ForEach(files, id: \.self) { name in
                configRow(name, symbol: "doc.text", open: name)
                rowDivider
            }
            configRow("Open config folder", symbol: "folder", open: nil)
        }
    }

    private func configRow(_ title: String, symbol: String, open fileName: String?) -> some View {
        let id = fileName ?? "__folder__"
        return Button { openConfig(fileName) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundColor(Color(nsColor: Chrome.accent))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, design: fileName == nil ? .default : .monospaced))
                    .foregroundColor(Color(nsColor: Chrome.text))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(hoveredConfig == id ? Color(nsColor: Chrome.hover) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredConfig = id } else if hoveredConfig == id { hoveredConfig = nil }
        }
    }

    // MARK: - Actions & Persistence

    private func openConfig(_ name: String?) {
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

    private func applyFullConfig(_ full: ToolData) {
        if let values = full["settings"] as? ToolData {
            settings = state.displaying(values)
            for key in textFields.keys where !dirtyTextFields.contains(key) {
                textFields[key] = formattedSetting(key)
            }
        }
        let rawThemes = full["termthemes"] as? ToolData ?? [:]
        let sorted = rawThemes.compactMap { id, entry -> (Double, String, GTPopupOption)? in
            guard let map = entry as? ToolData else { return nil }
            let order = (map["display:order"] as? NSNumber)?.doubleValue ?? 0
            let title = (map["display:name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (title?.isEmpty == false ? title! : id)
            let swatches = ["background", "foreground", "blue", "magenta"].compactMap { colorFromHex(map[$0] as? String) }
            return (order, label, GTPopupOption(value: id, label: label, swatches: swatches))
        }.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            return a.1.localizedCaseInsensitiveCompare(b.1) == .orderedAscending
        }.map(\.2)
        themeOptions = [GTPopupOption(value: "", label: "Native Default")] + sorted
    }

    private func reload() async {
        let window = ctx.anchor?.window as? WorkspaceWindow
        workspaceID = window?.workspaceID
        widgets = window?.host.widgetsVisible ?? false
        busy = true
        defer { busy = false }
        do {
            guard let full = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData else {
                throw FileProblem("Cannot load settings.")
            }
            applyFullConfig(full)
            ready = true
            if tab == "Command AI" { try await loadStatus() }
        } catch {
            result = error.localizedDescription
            failed = true
        }
    }

    private func save(_ changes: ToolData, refreshAI: Bool = false) {
        result = ""
        failed = false
        let id = state.beginSave(changes)
        let previous = state.saveTask
        state.saveTask = Task {
            await previous?.value
            do {
                _ = try await ctx.client.rpc("setconfig", changes)
                let full = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
                state.finishSave(id)
                if let full { applyFullConfig(full) }
                if refreshAI {
                    ai = [:]
                    try await loadStatus()
                }
            } catch {
                result = error.localizedDescription
                failed = true
                let full = try? await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
                state.finishSave(id)
                if let full { applyFullConfig(full) }
            }
        }
    }

    private func loadStatus(refresh: Bool = false) async throws {
        ai = try await ctx.client.rpc("commandaistatus", ["refresh": refresh], timeoutMS: 20_000) as? ToolData ?? [:]
        models = info["models"] as? [String] ?? []
    }

    private func fetchModels() {
        perform {
            let request = ["engine": engine, "baseurl": textFields["commandai:baseurl"] ?? formattedSetting("commandai:baseurl")]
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
            guard ai["engine"] as? String == engine,
                  let name, !name.isEmpty, name == info["secretname"] as? String,
                  endpoint == info["baseurl"] as? String else {
                key = ""
                throw FileProblem("Engine settings changed. Check the endpoint and try again.")
            }
            let value: Any = remove ? NSNull() as Any : key.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await ctx.client.rpc("setsecrets", [name: value])
            key = ""
            try await loadStatus(refresh: true)
            result = remove ? "Saved key removed." : "Key saved."
        }
    }
}
