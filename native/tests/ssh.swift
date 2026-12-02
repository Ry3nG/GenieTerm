// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

@MainActor
func testLoopbackSSH(client: WaveClient) async throws {
    let env = ProcessInfo.processInfo.environment
    guard env["GENIETERM_TEST_SSH"] == "1",
          let name = env["GENIETERM_TEST_FILE_CONNECTION"], name == "gt-native-loopback",
          let remote = env["GENIETERM_TEST_FILE_DIRECTORY"], remote.hasPrefix("/private/tmp/gt-"),
          let port = Int(env["GENIETERM_TEST_PORT"] ?? "") else {
        throw WaveError("Run the SSH test through native/tests/ssh.py.")
    }
    _ = try await client.rpc("connensure", ["connname": name], timeoutMS: 10_000)
    let info = try await client.rpc("remotegetinfo", NSNull(), route: "conn:" + name) as? [String: Any]
    guard info?["homedir"] as? String == remote else { throw WaveError("Wrong remote home.") }
    let listener = try await client.rpc("portforwardstart", ["connname": name, "remoteport": port]) as? [String: Any]
    guard let local = listener?["localport"] as? Int, let id = listener?["id"] as? String, local != port else {
        throw WaveError("Could not forward the loopback service.")
    }
    let url = URL(string: "http://127.0.0.1:\(local)")!
    let (bytes, _) = try await URLSession.shared.data(from: url)
    guard bytes == Data("GenieTerm loopback".utf8) else { throw WaveError("Unexpected forwarded response.") }
    _ = try await client.rpc("portforwardstop", ["id": id])
    try await testRemoteFiles(client: client, connection: name, directory: remote)
    try await testMarkdown(client: client, connection: name, home: URL(fileURLWithPath: remote))
    try await testDurableJob(client: client, name: name, remote: remote)
    print("Loopback SSH host, port forwarding, files, durable output recovery, and restart passed.")
}

@MainActor
private func testDurableJob(client: WaveClient, name: String, remote: String) async throws {
    guard let data = try await client.service("client", "GetClientData", []) as? [String: Any],
          let windowID = (data["windowids"] as? [String])?.first,
          let window = try await client.service("window", "GetWindow", [windowID]) as? [String: Any],
          let workspaceID = window["workspaceid"] as? String,
          let tabID = try await client.service("workspace", "CreateTab", [workspaceID, "SSH test", false]) as? String else {
        throw WaveError("Cannot create an SSH tab.")
    }
    let meta: [String: Any] = ["view": "term", "controller": "shell", "connection": name, "term:durable": true]
    let ref = try await client.rpc("createblock", ["tabid": tabID, "blockdef": ["meta": meta]]) as? String
    guard let ref, ref.hasPrefix("block:") else { throw WaveError("Cannot create an SSH block.") }
    let blockID = String(ref.dropFirst(6))
    var page = gt_open_external(90, 30, { _ in }, nil)!
    var shell = WaveTerminal(client: client, tabID: tabID, blockID: blockID, terminal: page, cols: 90, rows: 30)
    defer { shell.close(); gt_close(page) }

    func waitFor(_ marker: String) async throws {
        for _ in 0..<300 {
            if let contents = gt_text_range(page, 0, 0, 89, 29) {
                let screen = String(cString: contents)
                gt_free_string(contents)
                if screen.contains(marker) { return }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw WaveError("Durable terminal timed out waiting for \(marker).")
    }
    func jobID() async throws -> String {
        let status = try await client.rpc("blockjobstatus", blockID) as? [String: Any]
        guard status?["status"] as? String == "connected", let id = status?["jobid"] as? String, !id.isEmpty
        else { throw WaveError("Durable job is not connected.") }
        return id
    }
    try await shell.start()
    let id = try await jobID()
    let token = UUID().uuidString.prefix(8)
    // The file handshake guarantees that the output is written after detaching.
    shell.input(Data(("token=\(token); echo ready-$token; " +
                      "while [[ ! -f ~/release ]]; do sleep .05; done; " +
                      "echo offline-$token; touch ~/written\r").utf8))
    try await waitFor("ready-\(token)")
    _ = try await client.rpc("jobcontrollerdisconnectjob", id)
    let home = URL(fileURLWithPath: remote, isDirectory: true)
    try Data().write(to: home.appendingPathComponent("release"))
    let written = home.appendingPathComponent("written").path
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: written) {
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard FileManager.default.fileExists(atPath: written) else { throw WaveError("Detached remote shell stopped.") }
    try await shell.reconnect()
    try await waitFor("offline-\(token)")
    guard try await jobID() == id else { throw WaveError("Reconnection replaced the remote job.") }
    shell.close()
    gt_close(page)
    page = gt_open_external(90, 30, { _ in }, nil)!
    client.stop()
    try await client.start()
    shell = WaveTerminal(client: client, tabID: tabID, blockID: blockID, terminal: page, cols: 90, rows: 30)
    try await shell.start()
    guard try await jobID() == id else { throw WaveError("Server restart replaced the remote job.") }
    try await waitFor("offline-\(token)")
    shell.input(Data("echo restored-$token\r".utf8))
    try await waitFor("restored-\(token)")
    let file = try await client.terminalFile(blockID, offset: 0)
    let content = String(decoding: file.bytes, as: UTF8.self)
    guard content.components(separatedBy: "offline-\(token)").count == 2 else {
        throw WaveError("Duplicate or missing stored output after reconnect.")
    }
    shell.close()
    _ = try await client.rpc("jobcontrollerexitjob", id)
    _ = try await client.service("workspace", "CloseTab", [workspaceID, tabID, true])
}
