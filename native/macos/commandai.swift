// Copyright 2026, GenieTerm. Apache-2.0.
import SwiftUI

@MainActor
struct AIComposer: View {
    let ctx: ToolContext
    let close: () -> Void
    @State var mode: String
    var command: CommandMark?
    var captured: String?
    @State private var prompt = ""
    @State private var selection = ""
    @State private var includeOutput = true
    @State private var summary = ""
    @State private var error = ""
    @State private var engine = ""
    @State private var proposals = [ToolData]()
    @State private var previous = [ToolData]()
    @State private var preview = ""
    @State private var showPreview = false
    @State private var busy: Task<Void,Never>?
    @State private var requestID = ""
    @State private var mark: CommandMark?
    @State private var output = ""
    @State private var initialCwd = ""

    private func request() -> ToolData {
        var context: ToolData = ["connection":ctx.host, "cwd":initialCwd,
            "shell":ctx.terminal?.screen?.shell ?? "",
            "recentcommands":Array(NativeHistory.shared.recent(connection:ctx.host).prefix(8))]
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
        guard busy == nil else { return }
        requestID = UUID().uuidString
        let data = request()
        let text = prompt
        error = ""
        busy = Task {
            defer { busy = nil }
            do {
                let result = try await ctx.client.rpc(prepare ? "commandaipreview" : "commandairun", data) as? ToolData ?? [:]
                try Task.checkCancellation()
                if prepare {
                    preview = [result["destination"],result["system"],result["message"]]
                        .compactMap { $0 as? String }.joined(separator:"\n\n")
                    showPreview = true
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

    private func accept(_ text: String, run: Bool) {
        if run && CommandRuntime.shared.classify(text).level == "danger" {
            guard confirmAction("Run this command?", text) else { return }
        }
        guard ctx.terminal?.insertCommand(text, run:run) == true else {
            error = "Select an idle shell with bracketed paste for multi-line input, or copy the command."
            return
        }
        close()
    }

    private func proposal(_ item: ToolData) -> some View {
        let text = item["command"] as? String ?? ""
        let risk = CommandRuntime.shared.classify(text)
        return GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                Text(item["explanation"] as? String ?? "").foregroundStyle(.secondary)
                if risk.level != "safe" {
                    Text(risk.level.capitalized + " · " + risk.reasons.joined(separator:", "))
                        .foregroundColor(risk.level == "danger" ? .red : .orange)
                }
                HStack {
                    Spacer()
                    Button("Copy") { copyToolText(text) }
                    Button("Insert") { accept(text, run:false) }.disabled(ctx.terminal == nil)
                    Button("Run") { accept(text, run:true) }.disabled(ctx.terminal == nil)
                }
            }.padding(5)
        }
    }

    private func handoff(_ name: String) {
        copyToolText(preview)
        ctx.open(["view":"term","controller":"cmd","cmd":name,"connection":ctx.host,
                  "cmd:cwd":initialCwd,"cmd:runonstart":true,"cmd:runonce":true])
        showPreview = false
        close()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: $mode) {
                    Text("Compose").tag("compose")
                    Text("Fix").tag("fix")
                    Text("Explain").tag("explain")
                }.labelsHidden().pickerStyle(.segmented)
                Button(engine.isEmpty ? "Choose Engine…" : engine) { ctx.show("settings") }
            }
            if mode != "compose", let mark {
                Text(mark.text).font(.system(.body, design:.monospaced)).lineLimit(2)
                Toggle("Include output", isOn:$includeOutput)
            }
            if !selection.isEmpty {
                HStack {
                    Text(selection).lineLimit(2).foregroundStyle(.secondary)
                    Spacer(); Button("Remove Selection") { selection = "" }
                }
            }
            ScrollView {
                VStack(alignment:.leading, spacing:12) {
                    Text(summary).textSelection(.enabled)
                    ForEach(Array(proposals.enumerated()), id:\.offset) { _, item in proposal(item) }
                }.frame(maxWidth:.infinity, alignment:.leading)
            }
            if !error.isEmpty { Text(error).textSelection(.enabled) }
            TextField(previous.isEmpty ? "What would you like to do?" : "Refine the response", text:$prompt)
            HStack {
                Button("Review Context…") { run(prepare:true) }.disabled(busy != nil)
                Spacer()
                if busy != nil { ProgressView().controlSize(.small); Button("Cancel") { cancel() } }
                else {
                    Button("Ask") { run(prepare:false) }.keyboardShortcut(.defaultAction)
                        .disabled(mode == "compose" && prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            mark = command ?? ctx.terminal?.retainedCommands().last
            output = captured ?? mark.flatMap { ctx.terminal?.output(of:$0) } ?? ""
            initialCwd = mark.flatMap { URL(string:$0.directory)?.path } ?? ctx.cwd
            if mode == "compose" { initialCwd = ctx.cwd; prompt = ctx.terminal?.promptInput?.text ?? "" }
            selection = ctx.terminal?.selectedText ?? ""
        }
        .task {
            let data = try? await ctx.client.rpc("getfullconfig", NSNull()) as? ToolData
            let settings = data?["settings"] as? ToolData
            includeOutput = settings?["commandai:includeoutput"] as? Bool ?? true
            engine = settings?["commandai:engine"] as? String ?? ""
        }
        .onDisappear(perform: cancel)
        .sheet(isPresented:$showPreview) {
            VStack(alignment:.leading) {
                ScrollView { Text(preview).font(.system(.body,design:.monospaced)).textSelection(.enabled) }
                HStack {
                    Button("Back") { showPreview = false }
                    Spacer()
                    Button("Copy & Open Codex") { handoff("codex") }
                    Button("Copy & Open Claude") { handoff("claude") }
                }
            }.padding(18).frame(width:560,height:420)
        }
    }
}
