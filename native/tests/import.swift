// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation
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
    let ref = try await source.rpc("createblock", ["tabid": tab, "blockdef": ["meta": ["view": "term", "controller": "shell"]]]) as! String
    let id = String(ref.dropFirst(6))
    _ = try await source.rpc("controllerresync", ["tabid": tab, "blockid": id])
    for _ in 0..<100 {
        if try await source.terminalFile(id, offset: 0).size > 0 { break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    let text = Data("\r\ntransferred terminal\r\n".utf8)
    _ = try await source.rpc("controllerappendoutput", ["blockid": id, "data64": text.base64EncodedString()])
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
    try Data().write(to: source.configDirectory.appendingPathComponent("secrets.enc"))
    try Data("""
        {"version":1,"history":[{"id":"h","command":"pwd","status":"running","blockid":"\(id)",
         "tabid":"\(tab)","cwd":"/","shell":"zsh","connection":"local","startts":123,"donets":null,"commandblockid":1}]}
        """.utf8).write(to: source.dataDirectory.appendingPathComponent("command-library.json"))
    try await transfer()
    guard try Data(contentsOf: dbPath) == before else { throw WaveError("Import changed the source store.") }
    let imported = WaveClient(profile: target)
    try await imported.start()
    defer { imported.stop() }
    let copied = try await imported.service("client", "GetClientData", []) as! [String: Any]
    let object = try await imported.service("object", "GetObject", [ref]) as! [String: Any]
    let meta = object["meta"] as! [String: Any]
    let file = try await imported.terminalFile(id, offset: 0)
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
