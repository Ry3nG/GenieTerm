// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import SQLite3

@MainActor
func testWaveImport(client: WaveClient) async throws {
    guard ProcessInfo.processInfo.environment["GENIETERM_NATIVE_HOME"] != nil else {
        throw WaveError("The import test requires an isolated profile.")
    }
    let fm = FileManager.default
    let root = client.dataDirectory.deletingLastPathComponent().appendingPathComponent("im")
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let source = WaveClient(profile: root.appendingPathComponent("a"))
    let target = root.appendingPathComponent("b")
    let welcome = ProfileWelcome(data: source.dataDirectory, config: source.configDirectory, destination: target)
    welcome.show(cancel: {})
    try await Task.sleep(nanoseconds: 150_000_000)
    guard let panel = NSApp.windows.first(where: { $0.delegate === welcome }) else {
        throw WaveError("Import choices did not appear.")
    }
    panel.contentView?.layoutSubtreeIfNeeded()
    guard panel.frame.height < 500, panel.frame.width < 640 else {
        throw WaveError("Import choices extended outside the welcome window.")
    }
    welcome.close()
    func transfer() async throws {
        try await WaveImport.transfer(data: source.dataDirectory, config: source.configDirectory, to: target)
    }
    try await source.start()
    defer { source.stop() }
    do {
        try await transfer()
        throw WaveError("Imported a locked profile.")
    } catch let error as WaveError where error.message.hasPrefix("Quit GenieTerm") {}
    let original = try await source.service("client", "GetClientData", []) as! [String: Any]
    let windowID = (original["windowids"] as! [String])[0]
    let window = try await source.service("window", "GetWindow", [windowID]) as! [String: Any]
    let tab = try await source.service("workspace", "CreateTab", [window["workspaceid"]!, "Transfer", true]) as! String
    // Give the source a real, completed PTY command. Stopping a server on
    // the first byte of output can hang up zsh during its startup scripts.
    let commandMeta: [String: Any] = ["view": "term", "controller": "cmd", "cmd": "/bin/echo",
                               "cmd:shell": false, "cmd:args": ["transferred", "terminal"], "cmd:runonstart": true]
    let ref = try await source.rpc("createblock", ["tabid": tab, "blockdef": ["meta": commandMeta]]) as! String
    let id = String(ref.dropFirst(6))
    _ = try await source.rpc("controllerresync", ["tabid": tab, "blockid": id])
    let text = Data("transferred terminal".utf8)
    var completed = false
    for _ in 0..<200 {
        let status = try await source.service("block", "GetControllerStatus", [id]) as? [String: Any]
        if status?["shellprocstatus"] as? String == "done",
           try await source.terminalFile(id, offset: 0).bytes.range(of: text) != nil {
            completed = true
            break
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard completed else { throw WaveError("Source command did not finish before import.") }
    source.stop()
    let dbPath = source.dataDirectory.appendingPathComponent("db/waveterm.db")
    var db: OpaquePointer?
    guard sqlite3_open_v2(dbPath.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
        throw WaveError("Cannot prepare the source database.")
    }
    let modified = sqlite3_exec(db, """
        UPDATE db_block SET data=json_set(data, '$.jobid','\(UUID().uuidString)',
            '$.meta.controller','cmd', '$.meta."cmd:runonce"', json('true'))
        """, nil, nil, nil)
    sqlite3_close(db)
    guard modified == SQLITE_OK else { throw WaveError("Cannot simulate a source job.") }
    let before = try Data(contentsOf: dbPath)
    let settings = Data(#"{"term:fontsize":17}"#.utf8)
    try settings.write(to: source.configDirectory.appendingPathComponent("settings.json"))
    let widgets = source.configDirectory.appendingPathComponent("widgets")
    try fm.createDirectory(at: widgets, withIntermediateDirectories: true)
    try Data(#"{"monitor":{"label":"Monitor","blockdef":{"meta":{"view":"host"}}}}"#.utf8)
        .write(to: source.configDirectory.appendingPathComponent("widgets.json"))
    try Data(#"{"editor":{"label":"Editor","blockdef":{"meta":{"view":"term","controller":"cmd","cmd":"vi"}}}}"#.utf8)
        .write(to: widgets.appendingPathComponent("local.json"))
    try Data().write(to: source.configDirectory.appendingPathComponent("secrets.enc"))
    try Data("""
        {"version":1,"history":[{"id":"h","command":"pwd","status":"running","blockid":"\(id)",
         "tabid":"\(tab)","cwd":"/","shell":"zsh","connection":"local","startts":123,"donets":null,"commandblockid":1}]}
        """.utf8).write(to: source.dataDirectory.appendingPathComponent("command-library.json"))
    try await transfer()
    do {
        try await transfer()
        throw WaveError("Import replaced an existing native profile.")
    } catch let error as WaveError where error.message == "The native profile already exists." {}
    guard try Data(contentsOf: dbPath) == before else { throw WaveError("Import changed the source store.") }
    let imported = WaveClient(profile: target)
    try await imported.start()
    defer { imported.stop() }
    let copied = try await imported.service("client", "GetClientData", []) as! [String: Any]
    let object = try await imported.service("object", "GetObject", [ref]) as! [String: Any]
    let meta = object["meta"] as! [String: Any]
    let file = try await imported.terminalFile(id, offset: 0)
    let config = try await imported.rpc("getfullconfig", NSNull()) as? ToolData
    let tools = WorkspaceWidget.list(config?["widgets"] as? ToolData ?? [:], workspaceID: "")
    guard tools.contains(where: { $0.name == "Monitor" }),
          tools.contains(where: { $0.name == "Editor" && $0.needsReview }) else {
        throw WaveError("Import lost custom tools or their command review.")
    }
    let history = try Data(contentsOf: imported.dataDirectory.appendingPathComponent("command-history.json"))
    guard copied["oid"] as? String != original["oid"] as? String,
          copied["windowids"] as? [String] == original["windowids"] as? [String],
          object["jobid"] == nil, meta["cmd:runonce"] as? Bool == false, meta["cmd:runonstart"] as? Bool == false,
          file.bytes.range(of: text) != nil, String(decoding: history, as: UTF8.self).contains("unknown"),
          try Data(contentsOf: imported.configDirectory.appendingPathComponent("settings.json")) == settings,
          !fm.fileExists(atPath: imported.configDirectory.appendingPathComponent("secrets.enc").path) else {
        throw WaveError("Incomplete or unsafe profile transfer.")
    }
    print("Closed-profile import, independent client identity, command history and PTY output passed.")
}
