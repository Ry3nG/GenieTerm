// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

private extension View {
    @ViewBuilder func commandShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if let shortcut { self.keyboardShortcut(shortcut) }
        else { self }
    }
}

@MainActor
func showCommandAI(ctx: ToolContext, mode: String, command: CommandMark? = nil, captured: String? = nil) {
    let terminal = ctx.terminal
    let target = command ?? terminal?.activeCommand() ?? terminal?.screen?.latest
    let fromToolbar = terminal?.inspectMark != nil || command != nil
    terminal?.inspectMark = nil
    terminal?.suggestions?.dismiss()
    let selection = fromToolbar ? "" : String((terminal?.selectedText ?? "").prefix(4000))
    let output = captured.map { String($0.suffix(8000)) } ?? target.flatMap { terminal?.output(of:$0,limit:8000) }
    ToolPanels.shared.show("Command AI", size:NSSize(width:740, height:350), in:terminal) {
        AIComposer(ctx:ctx, close:$0, mode:mode, command:target, captured:output, initialSelection:selection)
    }
}

struct CommandAIOptions {
    let enabled: Bool
    let engine: String
    let includeOutput: Bool

    init(_ config: ToolData, host: String) {
        let settings = config["settings"] as? ToolData ?? [:]
        let remote = (config["connections"] as? ToolData)?[host] as? ToolData
        enabled = settings["term:commandcomposer"] as? Bool == true &&
            remote?["term:commandcomposer"] as? Bool != false
        engine = settings["commandai:engine"] as? String ?? ""
        includeOutput = settings["commandai:includeoutput"] as? Bool == true
    }
    func shouldSubmit(mode: String, command: String, selection: String) -> Bool {
        enabled && !engine.isEmpty && ["fix","explain"].contains(mode) && (!command.isEmpty || !selection.isEmpty)
    }
}

@MainActor
struct AIComposer: View {
    let ctx: ToolContext
    let close: () -> Void
    @State var mode: String
    var command: CommandMark?
    var captured: String?
    var initialSelection = ""
    @State private var prompt = ""
    @FocusState private var promptFocused: Bool
    @State private var selection = ""
    @State private var includeOutput = false
    @State private var initialized = false
    @State private var loaded = false
    @State private var autoSubmitted = false
    @State private var confirming: String?
    @State private var summary = ""
    @State private var error = ""
    @State private var engine = ""
    @State private var proposals = [ToolData]()
    @State private var previous = [ToolData]()
    @State private var busy: Task<Void,Never>?
    @State private var requestID = ""
    @State private var mark: CommandMark?
    @State private var output = ""
    @State private var initialCwd = ""

    private func request() -> ToolData {
        var context: ToolData = ["connection":ctx.host, "cwd":mode == "compose" ? ctx.cwd : initialCwd,
            "shell":ctx.terminal?.screen?.shell ?? ""]
        if mode == "compose" {
            context["recentcommands"] = Array(NativeHistory.shared.recent(connection:ctx.host).prefix(8))
        }
        if mode != "compose" {
            context["command"] = mark?.text
            context["exitcode"] = mark?.exitcode
            if includeOutput { context["output"] = String(output.suffix(8000)) }
        }
        if !selection.isEmpty { context["selection"] = String(selection.prefix(4000)) }
        return ["requestid":requestID, "task":mode, "prompt":prompt, "blockid":ctx.blockID,
                "context":context, "previous":Array(previous.suffix(4))]
    }

    private func run(prepare: Bool) {
        guard loaded, busy == nil else { return }
        if !prepare { autoSubmitted = true }
        confirming = nil
        requestID = UUID().uuidString
        let data = request()
        let text = prompt
        error = ""
        let owner = ctx.terminal?.window ?? NSApp.keyWindow
        let source = owner.flatMap { ToolPanels.shared.surface(in:$0)?.current }
        busy = Task { [weak owner, weak source] in
            defer { busy = nil; if !prepare { promptFocused = true } }
            do {
                let result = try await ctx.client.rpc(prepare ? "commandaipreview" : "commandairun", data) as? ToolData ?? [:]
                try Task.checkCancellation()
                if prepare {
                    let preview = [result["destination"],result["system"],result["message"]]
                        .compactMap { $0 as? String }.joined(separator:"\n\n")
                    guard let window = owner, let page = source,
                          ToolPanels.shared.surface(in:window)?.current === page,
                          page.title == "Command AI" && page.anchor === ctx.terminal else { return }
                    ToolPanels.shared.show("AI Context",size:NSSize(width:740,height:350),in:ctx.terminal) { finish in
                        CommandContextReview(ctx:ctx, text:preview, cwd:initialCwd, close:finish)
                    }
                    return
                }
                guard result["status"] as? String == "ok" else {
                    let detail = result["statusdetail"] as? String ?? result["status"] as? String ?? "No response"
                    throw WaveError(detail)
                }
                engine = result["enginelabel"] as? String ?? engine
                summary = result["summary"] as? String ?? ""
                proposals = result["proposals"] as? [ToolData] ?? []
                previous.append(["prompt":text, "commands":proposals.compactMap { $0["command"] as? String }])
                prompt = ""
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func cancel() {
        guard let busy else { return }
        let id = requestID
        busy.cancel()
        Task { _ = try? await ctx.client.rpc("commandaicancel", id) }
    }

    private func accept(_ text: String, run: Bool, reviewed: Bool = false) {
        guard busy == nil else { return }
        if run && !reviewed && CommandRuntime.shared.classify(text).level == "danger" {
            confirming = text
            return
        }
        guard ctx.terminal?.insertCommand(text, run:run) == true else {
            error = "Select an idle shell with bracketed paste for multi-line input, or copy the command."
            return
        }
        close()
    }

    private func proposal(_ item: ToolData, first: Bool) -> some View {
        let text = item["command"] as? String ?? ""
        let risk = CommandRuntime.shared.classify(text)
        return HStack(spacing:6) {
            RoundedRectangle(cornerRadius:2).fill(Color.accentColor).frame(width:2)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                Text(item["explanation"] as? String ?? "").foregroundStyle(.secondary)
                if risk.level != "safe" {
                    Text(risk.level.capitalized + " · " + risk.reasons.joined(separator:", "))
                        .foregroundColor(risk.level == "danger" ? .red : .orange)
                }
                HStack {
                    if confirming == text {
                        Button("Cancel") { confirming = nil }
                        Button("Confirm Run", role:.destructive) { accept(text, run:true, reviewed:true) }
                    } else {
                        Button("Insert") { accept(text, run:false) }
                            .buttonStyle(.borderedProminent)
                            .commandShortcut(first && prompt.isEmpty ? .defaultAction : nil)
                            .disabled(ctx.terminal == nil)
                        Button("Run") { accept(text, run:true) }
                            .commandShortcut(first && prompt.isEmpty ? KeyboardShortcut(.return,modifiers:.command) : nil)
                            .disabled(ctx.terminal == nil)
                        Button("Copy") { copyToolText(text) }
                    }
                    Spacer()
                }
            }.padding(6)
        }.background(Color(nsColor:Chrome.hover),in:RoundedRectangle(cornerRadius:7))
    }

    private func settings() {
        if let window = ctx.terminal?.window ?? NSApp.keyWindow,
           let page = ToolPanels.shared.surface(in:window)?.current {
            page.onReveal = { [weak page] in
                page?.onReveal = nil
                if !error.isEmpty { autoSubmitted = false; error = "" }
                loaded = false
                refresh += 1
            }
        }
        var block = ctx.block
        var meta = ctx.meta
        meta["file"] = "commandai"
        block["meta"] = meta
        showTool("settings", client:ctx.client, terminal:ctx.terminal, block:block, open:ctx.open)
    }

    @State private var refresh = 0

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker("", selection: $mode) {
                    Text("Compose").tag("compose")
                    Text("Fix").tag("fix")
                    Text("Explain").tag("explain")
                }.labelsHidden().pickerStyle(.segmented).disabled(busy != nil)
                Button(action: settings) {
                    Text(engine.isEmpty ? "Set up AI" : engine).lineLimit(1)
                }.disabled(busy != nil)
            }
            if mode != "compose", let mark {
                HStack {
                    Text(mark.text).font(.system(.body, design:.monospaced)).lineLimit(1).help(mark.text)
                    Text(mark.status).foregroundColor(mark.failed ? .red : .secondary)
                    Spacer()
                }
            }
            if !selection.isEmpty {
                HStack {
                    Text(selection).lineLimit(2).foregroundStyle(.secondary)
                    Spacer(); Button("Remove Selection") { selection = "" }
                }
            }
            ScrollView {
                VStack(alignment:.leading, spacing:12) {
                    if !error.isEmpty {
                        Text(error).textSelection(.enabled)
                    } else if busy != nil {
                        Text("Working…").foregroundStyle(.secondary)
                    } else if summary.isEmpty && proposals.isEmpty {
                        if mark?.exitcode == 127 && mode != "compose" {
                            Text("Exit 127 usually means the shell couldn’t find this command. Check the spelling or whether it’s installed.")
                        }
                        Text(engine.isEmpty && loaded ? "Choose an engine in Set up AI to get a response. You can review the context here first." :
                            "Review the context or describe what you’d like to do. Commands only run when you choose Run.")
                            .foregroundStyle(.secondary)
                    }
                    if !summary.isEmpty { Text(summary).textSelection(.enabled) }
                    ForEach(Array(proposals.enumerated()), id:\.offset) { index, item in proposal(item,first:index == 0) }
                }.frame(maxWidth:.infinity, alignment:.leading)
            }
            HStack {
                TextField(previous.isEmpty ? "Ask a question" : "Ask a follow-up", text:$prompt)
                    .focused($promptFocused).disabled(busy != nil)
                    .onSubmit {
                        if prompt.isEmpty, let command = proposals.first?["command"] as? String {
                            if confirming == nil { accept(command,run:false) }
                        } else if mode != "compose" || !prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                            run(prepare:false)
                        }
                    }
                if busy != nil { ProgressView().controlSize(.small); Button("Cancel") { cancel() } }
                else {
                    Button("Ask") { run(prepare:false) }.commandShortcut(proposals.isEmpty || !prompt.isEmpty ? .defaultAction : nil)
                        .disabled(!loaded || (mode == "compose" && prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
                }
            }
            HStack {
                Text(ctx.host.isEmpty ? "This computer" : ctx.host).lineLimit(1).help(initialCwd)
                if mode != "compose" {
                    Toggle("Include output", isOn:$includeOutput).disabled(!loaded || busy != nil)
                }
                Spacer()
                Button("What’s sent") { run(prepare:true) }
                    .help("Review the destination and context (⇧⌘I)")
                    .disabled(busy != nil || !loaded)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func initialize() async {
        // AppKit may handle a key equivalent before an embedded SwiftUI
        // button. Route it only to the active page in this window.
        if let window = ctx.terminal?.window ?? NSApp.keyWindow,
           let page = ToolPanels.shared.surface(in:window)?.current,
           page.title == "Command AI", page.anchor === ctx.terminal {
            page.reviewContext = { run(prepare:true) }
        }
        if !initialized {
            initialized = true
            mark = command
            output = captured ?? ""
            initialCwd = mark.flatMap { $0.directory.isEmpty ? nil : URL(string:$0.directory)?.path } ?? ctx.cwd
            if mode == "compose" { prompt = ctx.terminal?.promptInput?.text ?? "" }
            selection = initialSelection
            promptFocused = true
        }
        do {
            let config = try await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData ?? [:]
            try Task.checkCancellation()
            let options = CommandAIOptions(config, host:ctx.host)
            if !loaded {
                includeOutput = options.includeOutput && (refresh == 0 || includeOutput)
            }
            loaded = true
            engine = options.engine
            if !options.enabled { error = "Command AI is disabled for this terminal." }
            if !autoSubmitted && options.shouldSubmit(mode:mode, command:mark?.text ?? "", selection:selection) {
                run(prepare:false)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    var body: some View {
        composer
            .controlSize(.small)
            .onChange(of:mode) { _ in
                proposals = []; previous = []; summary = ""; confirming = nil; error = ""
            }
            .task(id:refresh) { await initialize() }
            .onDisappear(perform: cancel)
    }
}

@MainActor
private struct CommandContextReview: View {
    let ctx: ToolContext
    let text, cwd: String
    let close: () -> Void
    private func handoff(_ name: String) {
        copyToolText(text)
        close()
        ctx.open(["view":"term","controller":"cmd","cmd":name,"connection":ctx.host,
                  "cmd:cwd":cwd,"cmd:runonstart":true,"cmd:runonce":true])
    }
    var body: some View {
        VStack(alignment:.leading) {
            ScrollView { Text(text).font(.system(.body,design:.monospaced)).textSelection(.enabled) }
            HStack {
                Button("Copy") { copyToolText(text) }
                Spacer()
                Button("Copy & Open Codex") { handoff("codex") }
                Button("Copy & Open Claude") { handoff("claude") }
            }.controlSize(.small)
        }
    }
}
