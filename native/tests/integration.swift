// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

@MainActor
func testIntegration() async throws {
    guard let port = ProcessInfo.processInfo.environment["GENIETERM_TEST_PORT"],
          ProcessInfo.processInfo.environment["GENIETERM_TEST_SSH"] == "1" else {
        throw WaveError("The workspace tests require the isolated SSH fixture.")
    }
    let client = WaveClient()
    defer { NativeHistory.shared.flush(); client.stop() }
    try await client.start()
    try await testWaveServer(client: client)
    try await testLoopbackSSH(client: client)
    try await testFiles(client: client)
    try await testMarkdown(client: client)
    try await testTools(client, port: port)
    try await testVDOM(client: client)
    try await testWorkspace(client: client)
    try await testWaveImport(client: client)
}

@MainActor
private func testTools(_ client: WaveClient, port: String) async throws {
    let runtime = CommandRuntime.shared
    guard runtime.classify("pwd").level == "safe", runtime.classify("git push --force").level == "danger",
          runtime.isNaturalLanguage("请显示当前目录"), !runtime.isNaturalLanguage("git status") else {
        throw WaveError("Command classifier failed to load.")
    }
    let context: ToolData = ["shell": "zsh", "connId": "local", "cwd": client.configDirectory.path,
                             "requestKind": "manual", "recentCommands": ["printf history-marker"]]
    for (prefix, expected) in [("git che", "checkout"), ("printf hist", "history-marker"), ("cat ./conn", "connections.json")] {
        let matches: [ToolData] = await withCheckedContinuation { continuation in
            runtime.suggest(client: client, input: ShellInput(text: prefix, cursor: prefix.count), context: context) {
                continuation.resume(returning: $0)
            }
        }
        guard matches.contains(where: { ($0["label"] as? String)?.contains(expected) == true }) else {
            throw WaveError("No suggestion for \(prefix): \(matches.prefix(4))")
        }
    }
    let info = try await client.rpc("remotehostinfo", NSNull(), route: "conn:local") as? ToolData
    let widget = UUID().uuidString
    let rows = try await client.rpc("remoteprocesslist", ["widgetid": widget], route: "conn:local") as? ToolData
    _ = try await client.rpc("remoteprocesslist", ["widgetid": widget, "release": true], route: "conn:local")
    guard info?.isEmpty == false, (rows?["processes"] as? [ToolData])?.isEmpty == false else {
        throw WaveError("Host and process list did not populate.")
    }
    let endpoint = "http://127.0.0.1:\(port)/v1"
    _ = try await client.rpc("setconfig", ["commandai:engine": "openai", "commandai:baseurl": endpoint, "commandai:model": "test"])
    let request: ToolData = ["requestid": UUID().uuidString, "task": "compose", "prompt": "working directory TOKEN=private-marker",
                             "context": ["shell": "zsh", "distro": "test"]]
    var configured = false
    for _ in 0..<50 {
        let config = try await client.rpc("getfullconfig", NSNull()) as? ToolData
        if let settings = config?["settings"] as? ToolData, settings["commandai:baseurl"] as? String == endpoint,
           settings["commandai:engine"] as? String == "openai" { configured = true; break }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    guard configured else { throw WaveError("Local AI fixture did not load.") }
    let preview = try await client.rpc("commandaipreview", request) as? ToolData
    guard (preview?["message"] as? String)?.contains("private-marker") == false else {
        throw WaveError("AI preview did not redact the test value.")
    }
    let answer = try await client.rpc("commandairun", request) as? ToolData
    guard let proposals = answer?["proposals"] as? [ToolData], proposals.first?["command"] as? String == "pwd" else {
        throw WaveError("Local AI fixture failed: \(answer?["statusdetail"] ?? "No proposal")")
    }
    print("Completion, classifier, Host, processes, AI preview and local model transport passed.")
}
