// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

@MainActor
func testWaveServer(client: WaveClient) async throws {
    guard ProcessInfo.processInfo.environment["GENIETERM_NATIVE_HOME"] != nil else {
        throw WaveError("The server test requires an isolated profile.")
    }
    guard let info = try await client.service("client", "GetClientData", []) as? [String: Any],
          let windowID = (info["windowids"] as? [String])?.first,
          let window = try await client.service("window", "GetWindow", [windowID]) as? [String: Any],
          let workspaceID = window["workspaceid"] as? String,
          let tabID = try await client.service("workspace", "CreateTab", [workspaceID, "Terminal test", false]) as? String else {
        throw WaveError("Cannot create a test tab.")
    }
    let meta = ["view": "term", "controller": "shell"]
    let ref = try await client.rpc("createblock", ["tabid": tabID, "blockdef": ["meta": meta]]) as? String
    guard let ref, ref.hasPrefix("block:") else { throw WaveError("Cannot create a test terminal.") }
    let blockID = String(ref.dropFirst(6))
    let page = gt_open_external(85, 32, { _ in }, nil)!
    var terminal = WaveTerminal(client: client, tabID: tabID, blockID: blockID, terminal: page, cols: 85, rows: 32)
    defer { terminal.close(); gt_close(page) }
    func text() -> String {
        guard let value = gt_text_range(page, 0, 0, 90, 31) else { return "" }
        defer { gt_free_string(value) }
        return String(cString: value)
    }
    func waitFor(_ marker: String) async throws {
        for _ in 0..<500 {
            if text().contains(marker) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw WaveError("Timed out waiting for \(marker). Isolated terminal tail: \(text().suffix(400))")
    }
    try await terminal.start()
    gt_resize(page, 91, 32)
    terminal.resize(cols: 91, rows: 32)
    terminal.input(Data("stty size; printf '%s%s\\n' native- 中文\r".utf8))
    try await waitFor("native-中文")
    try await waitFor("32 91")
    let file = try await client.terminalFile(blockID, offset: 0)
    guard String(decoding: file.bytes, as: UTF8.self).contains("native-中文") else {
        throw WaveError("The Go store missed the last PTY output.")
    }
    // An inline menu erases its own row. Restoring straight into a narrower
    // pane would wrap the menu before that erase and leave stale text behind.
    let menu = "transient menu" + String(repeating: " ", count: 76) + "\r\u{1b}[2Kredraw-done"
    try await append(menu)
    try await waitFor("redraw-done")
    terminal.close()
    gt_reset(page, 76, 32)
    terminal = WaveTerminal(client: client, tabID: tabID, blockID: blockID, terminal: page, cols: 76, rows: 32)
    try await terminal.start()
    try await waitFor("native-中文")
    guard text().contains("redraw-done"), !text().contains("transient menu") else {
        throw WaveError("Historical output did not reflow after restoring the saved terminal size.")
    }
    // A cursor query needs a reply from the external Rust engine through controllerinput.
    terminal.input(Data("read -s -d R $'pos?\\e[6n'; printf '%s%s\\n' reply- done\r".utf8))
    try await waitFor("reply-done")
    // Drop one real WPS append. The next offset must trigger recovery from the retained file.
    func append(_ marker: String) async throws {
        let bytes = Data(("\r\n" + marker + "\r\n").utf8)
        _ = try await client.rpc("controllerappendoutput", ["blockid": blockID, "data64": bytes.base64EncodedString()])
    }
    _ = try await client.rpc("eventunsub", "blockfile")
    try await append("missing-packet")
    _ = try await client.rpc("eventsub", ["event": "blockfile", "scopes": [ref]])
    try await append("next-packet")
    try await waitFor("next-packet")
    for marker in ["missing-packet", "next-packet"] where text().components(separatedBy: marker).count != 2 {
        throw WaveError("Output gap recovery did not restore \(marker) exactly once.")
    }

    // Simulate a delayed truncate, stale payload and overlapping bytes after a new file epoch.
    let next = file.epoch + 1
    func publish(_ operation: String, _ epoch: Int, _ offset: Int, _ payload: String) async throws {
        let entry: [String: Any] = ["filename": "term", "zoneid": blockID, "fileop": operation,
                                    "fileepoch": epoch, "offset": offset, "data64": Data(payload.utf8).base64EncodedString()]
        _ = try await client.rpc("eventpublish", ["event": "blockfile", "scopes": [ref], "data": entry])
    }
    try await publish("append", next, 0, "new")
    try await waitFor("new")
    try await publish("truncate", next, 0, "")
    try await publish("append", next - 1, 3, "stale")
    try await publish("append", next, 1, "ew-epoch")
    try await waitFor("new-epoch")
    guard text().trimmingCharacters(in: .whitespacesAndNewlines) == "new-epoch" else {
        throw WaveError("Stale output survived an epoch change.")
    }
    terminal.close()
    _ = try await client.service("workspace", "CloseTab", [workspaceID, tabID, true])
    if ProcessInfo.processInfo.environment["GENIETERM_TEST_SECRETS"] == "1" {
        let testValue = UUID().uuidString
        _ = try await client.rpc("setsecrets", ["GT_TEST_VALUE": testValue])
        let path = client.configDirectory.appendingPathComponent("secrets.enc")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: path.path) {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let encrypted = try String(contentsOf: path, encoding: .utf8)
        guard encrypted.hasPrefix("gt1:"), !encrypted.contains(testValue) else {
            throw WaveError("Server store did not use the native encryption handler.")
        }
        client.stop()
        try await client.start()
        let saved = try await client.rpc("getsecrets", ["GT_TEST_VALUE"]) as? [String: String]
        guard saved?["GT_TEST_VALUE"] == testValue else { throw WaveError("Server could not decrypt its saved secret.") }
        print("Isolated encrypted store survived server restart.")
    }
    print("Go PTY resize, live output, cursor response, detach, and history replay passed.")
}
