// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import SQLite3

enum WaveImport {
    @MainActor
    static func offer(to client: WaveClient) async throws {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        let destination = client.dataDirectory.deletingLastPathComponent()
        guard env["GENIETERM_NATIVE_HOME"] == nil, !fm.fileExists(atPath: destination.path) else { return }
        let home = fm.homeDirectoryForCurrentUser
        func directory(_ key: String) -> URL? {
            guard let value = env[key], value.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        let legacy = directory("WAVETERM_HOME") ?? home.appendingPathComponent(".genieterm")
        let data: URL, config: URL
        if fm.fileExists(atPath: legacy.appendingPathComponent("wave.lock").path) {
            data = legacy
            config = legacy.appendingPathComponent("config")
        } else {
            data = directory("WAVETERM_DATA_HOME")
                ?? directory("XDG_DATA_HOME")?.appendingPathComponent("genieterm")
                ?? home.appendingPathComponent("Library/Application Support/genieterm")
            config = directory("WAVETERM_CONFIG_HOME")
                ?? directory("XDG_CONFIG_HOME")?.appendingPathComponent("genieterm")
                ?? home.appendingPathComponent(".config/genieterm")
        }
        guard fm.fileExists(atPath: data.appendingPathComponent("db/waveterm.db").path) else { return }
        let dialog = NSAlert()
        dialog.messageText = "Import your GenieTerm workspaces?"
        dialog.informativeText = """
            Quit GenieTerm before importing. GenieTerm Native can copy your layouts, saved output, command history, settings, themes and connection profiles from \(data.path). Shells start new sessions. Command blocks wait for Reconnect. Enter any stored passwords and API keys again.
            """
        dialog.addButton(withTitle: "Start Fresh")
        dialog.addButton(withTitle: "Import")
        dialog.addButton(withTitle: "Cancel")
        switch dialog.runModal() {
        case .alertFirstButtonReturn: return
        case .alertSecondButtonReturn: try await transfer(data: data, config: config, to: destination)
        default: throw CancellationError()
        }
    }

    @MainActor
    static func transfer(data: URL, config: URL, to destination: URL) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw WaveError("The native profile already exists.") }
        let lock = open(data.appendingPathComponent("wave.lock").path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { throw WaveError("Cannot open the GenieTerm profile lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw WaveError("Quit GenieTerm before importing its profile.") }

        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".gt-" + UUID().uuidString.prefix(10))
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }

        // A clean server creates the current schema and an independent signing key and client ID.
        let seed = WaveClient(profile: stage.appendingPathComponent("seed"))
        try await seed.start()
        seed.stop()
        let root = stage.appendingPathComponent("profile")
        try await Task.detached(priority: .userInitiated) {
            try prepare(stage: stage, data: data, config: config, root: root)
        }.value
        try Task.checkCancellation()
        guard renamex_np(root.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw WaveError("Could not install the imported profile. \(String(cString: strerror(errno)))")
        }
    }

    private static func copyFile(from source: URL, to target: URL) throws {
        let file = source.resolvingSymlinksInPath()
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw WaveError("Expected a regular file for \(file.lastPathComponent).")
        }
        try FileManager.default.copyItem(at: file, to: target)
    }

    private static func prepare(stage: URL, data: URL, config: URL, root: URL) throws {
        let fm = FileManager.default
        let newConfig = root.appendingPathComponent("config")
        let newData = root.appendingPathComponent("data")
        for dir in [newData, newConfig] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let dbDir = newData.appendingPathComponent("db")
        try fm.moveItem(at: stage.appendingPathComponent("seed/data/db"), to: dbDir)
        for name in ["waveterm.db", "filestore.db"] {
            // SQLite can update a shared memory index on open. Work exclusively on private snapshots.
            for suffix in ["", "-wal"] {
                let source = data.appendingPathComponent("db/" + name + suffix)
                if !suffix.isEmpty && !fm.fileExists(atPath: source.path) { continue }
                try copyFile(from: source, to: stage.appendingPathComponent(name + suffix))
            }
        }
        try copyRows(into: dbDir, from: stage)
        try migrateHistory(from: data, to: newData)
        for file in ["settings.json", "connections.json", "termthemes.json"] {
            let original = config.appendingPathComponent(file)
            if fm.fileExists(atPath: original.path) {
                try copyFile(from: original, to: newConfig.appendingPathComponent(file))
            }
        }
    }

    private static func migrateHistory(from data: URL, to target: URL) throws {
        let candidates = ["command-history.json", "command-library.json"].map(data.appendingPathComponent)
        guard let source = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
        guard let store = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any],
              [1, 2].contains(store["version"] as? Int ?? 0), let history = store["history"] as? [[String: Any]] else {
            throw WaveError("Unrecognized GenieTerm command history format.")
        }
        var entries: [String: HistoryEntry] = [:]
        for var item in history {
            if item["status"] as? String == "running" { item["status"] = "unknown" }
            if item["connection"] as? String == "local" { item["connection"] = "" }
            if item["donets"] as? Int64 == nil { item["donets"] = 0 }
            let bytes = try JSONSerialization.data(withJSONObject: item)
            guard let entry = try? JSONDecoder().decode(HistoryEntry.self, from: bytes),
                  !entry.id.isEmpty, !entry.command.isEmpty, !entry.command.hasPrefix(" "),
                  entry.command.utf16.count <= 4096, entry.startts > 0,
                  !entry.command.unicodeScalars.contains(where: { scalar in
                      let n = scalar.value
                      return (n < 32 && ![9, 10, 13].contains(n)) || n == 127 ||
                             (0x202a...0x202e).contains(n) || (0x2066...0x2069).contains(n)
                  }) else { continue }
            entries[entry.id] = entry
        }
        struct Store: Encodable {
            let version = 2
            let revision = 0
            let history: [HistoryEntry]
        }
        let retained = entries.values.sorted { $0.startts > $1.startts }.prefix(500)
        let path = target.appendingPathComponent("command-history.json")
        try JSONEncoder().encode(Store(history: Array(retained))).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    private static func copyRows(into target: URL, from source: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(target.appendingPathComponent("waveterm.db").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw WaveError("Cannot open the staged workspace database.")
        }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw WaveError("Cannot import the GenieTerm database. " + String(cString: sqlite3_errmsg(db)))
            }
        }
        func check(_ sql: String, expect: String) throws {
            var result: OpaquePointer?
            defer { sqlite3_finalize(result) }
            guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK,
                  sqlite3_step(result) == SQLITE_ROW,
                  let text = sqlite3_column_text(result, 0), String(cString: text) == expect else {
                throw WaveError("Incompatible or damaged GenieTerm profile.")
            }
        }
        func attach(_ path: URL, as name: String) throws {
            let quoted = path.path.replacingOccurrences(of: "'", with: "''")
            try run("ATTACH DATABASE '\(quoted)' AS \(name)")
        }
        try attach(target.appendingPathComponent("filestore.db"), as: "files")
        try attach(source.appendingPathComponent("waveterm.db"), as: "previous")
        try attach(source.appendingPathComponent("filestore.db"), as: "raw")
        for (old, new) in [("previous", "main"), ("raw", "files")] {
            try check("PRAGMA \(old).quick_check", expect: "ok")
            try check("""
                SELECT a.version = b.version AND a.dirty = 0 AND b.dirty = 0
                FROM \(old).schema_migrations a, \(new).schema_migrations b
                """, expect: "1")
        }
        try check("SELECT count(*) FROM previous.db_client", expect: "1")
        try run("BEGIN IMMEDIATE")
        for type in ["window", "workspace", "tab", "layout", "block"] {
            let object = type == "block" ? "json_remove(data, '$.jobid')" : "data"
            try run("""
                DELETE FROM main.db_\(type);
                INSERT INTO main.db_\(type) (oid, version, data)
                    SELECT oid, version, \(object) FROM previous.db_\(type);
                """)
        }
        try run("""
            UPDATE main.db_block SET data = json_set(data,
                '$.meta."cmd:runonstart"', json('false'), '$.meta."cmd:runonce"', json('false'))
                WHERE json_extract(data, '$.meta.controller') = 'cmd';
            UPDATE main.db_client SET data = json_set(data, '$.windowids',
                json((SELECT json_extract(data, '$.windowids') FROM previous.db_client)));
            INSERT INTO files.db_wave_file
                SELECT f.* FROM raw.db_wave_file f JOIN main.db_block b ON b.oid = f.zoneid
                WHERE f.name = 'term';
            INSERT INTO files.db_file_data
                SELECT p.* FROM raw.db_file_data p JOIN files.db_wave_file f
                ON f.zoneid = p.zoneid AND f.name = p.name WHERE p.name = 'term';
            COMMIT;
            """)
    }
}
