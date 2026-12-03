// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import SQLite3
import SwiftUI

enum WaveImport {
    @MainActor
    static func welcome(for client: WaveClient) -> ProfileWelcome? {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        let destination = client.dataDirectory.deletingLastPathComponent()
        guard env["GENIETERM_NATIVE_HOME"] == nil, !fm.fileExists(atPath: destination.path) else { return nil }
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
        guard fm.fileExists(atPath: data.appendingPathComponent("db/waveterm.db").path),
              fm.fileExists(atPath: data.appendingPathComponent("wave.lock").path) else { return nil }
        return ProfileWelcome(data: data, config: config, destination: destination)
    }

    @MainActor
    static func transfer(data: URL, config: URL, to destination: URL) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw WaveError("The native profile already exists.") }
        let lock = open(data.appendingPathComponent("wave.lock").path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { throw WaveError("Cannot open the GenieTerm profile lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw WaveError("Quit GenieTerm Desktop before importing its profile.") }

        try Task.checkCancellation()
        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".gt-" + UUID().uuidString.prefix(10))
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }

        // A clean server creates the current schema and an independent signing key and client ID.
        let seed = WaveClient(profile: stage.appendingPathComponent("seed"))
        try await seed.start()
        seed.stop()
        let root = stage.appendingPathComponent("profile")
        try Task.checkCancellation()
        let copy = Task.detached(priority: .userInitiated) {
            try prepare(stage: stage, data: data, config: config, root: root)
        }
        try await withTaskCancellationHandler(operation: { try await copy.value }, onCancel: { copy.cancel() })
        try Task.checkCancellation()
        guard renamex_np(root.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw WaveError("Could not install the imported profile. \(String(cString: strerror(errno)))")
        }
    }

    private static func copyFile(from source: URL, to target: URL) throws {
        try Task.checkCancellation()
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
        // The server merges section/*.json with section.json. Copy both so
        // imported host overrides and custom tools resolve as on Desktop.
        for section in ["settings", "connections", "termthemes", "widgets"] {
            let original = config.appendingPathComponent(section + ".json")
            if fm.fileExists(atPath: original.path) {
                try copyFile(from: original, to: newConfig.appendingPathComponent(original.lastPathComponent))
            }
            let parts = config.appendingPathComponent(section)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: parts.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let folder = newConfig.appendingPathComponent(section)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in try fm.contentsOfDirectory(atPath: parts.path) where name.hasSuffix(".json") {
                let file = parts.appendingPathComponent(name)
                if fm.fileExists(atPath: file.path, isDirectory: &isDir), isDir.boolValue { continue }
                try copyFile(from: file, to: folder.appendingPathComponent(name))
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
        sqlite3_progress_handler(db, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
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

// Keep the welcome page until a workspace replaces it. No profile or backend
// is opened while waiting, and a failed copy always returns to this choice.
@MainActor
final class ProfileWelcome: NSObject, ObservableObject, NSWindowDelegate {
    let data: URL
    private let config: URL
    private let destination: URL
    private var window: NSWindow?
    private var cancel: (() -> Void)?
    private var reply: CheckedContinuation<Bool, Never>?
    @Published private(set) var progress: String?
    @Published private(set) var error = ""

    init(data: URL, config: URL, destination: URL) {
        self.data = data
        self.config = config
        self.destination = destination
    }

    func show(cancel: @escaping () -> Void) {
        self.cancel = cancel
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 584, height: 402),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = "GenieTerm"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Chrome.panel
        window.delegate = self
        let content = NSHostingView(rootView: WelcomeView(page: self))
        // Measuring wrapped labels at zero width can push this fixed window's
        // minimum height far beyond the display and hide both import choices.
        content.sizingOptions = []
        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func quit() { cancel?() }
    func windowWillClose(_ notification: Notification) { quit() }

    func close() {
        window?.delegate = nil
        window?.close()
        window = nil
    }

    func select(copy: Bool) {
        guard let reply else { return }
        self.reply = nil
        reply.resume(returning: copy)
    }

    func decide() async throws {
        while true {
            try Task.checkCancellation()
            let copy = await withTaskCancellationHandler {
                await withCheckedContinuation { (choice: CheckedContinuation<Bool, Never>) in
                    if Task.isCancelled { choice.resume(returning: false) }
                    else { reply = choice }
                }
            } onCancel: {
                Task { @MainActor in self.select(copy: false) }
            }
            try Task.checkCancellation()
            if copy {
                progress = "Importing a copy…"
                do { try await WaveImport.transfer(data: data, config: config, to: destination) }
                catch {
                    try Task.checkCancellation()
                    self.error = error.localizedDescription
                    progress = nil
                    continue
                }
            }
            progress = "Opening your workspace…"
            return
        }
    }
}

@MainActor
private struct WelcomeView: View {
    @ObservedObject var page: ProfileWelcome

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 62, height: 62).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to GenieTerm 2").font(.system(size: 22, weight: .semibold))
                    Text("Import your 1.x workspaces once or start fresh. Your previous profile stays unchanged.")
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("Existing Desktop profile", systemImage: "rectangle.stack").font(.headline)
                Text((page.data.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(page.data.path)
                Divider()
                Text("Quit Desktop to copy workspaces, terminal output, history, settings, themes, custom tools and connections.")
                Text("Shells start fresh. Command blocks wait for Reconnect. Saved passwords and API keys aren’t copied.").foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true).padding(16)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: Chrome.raised)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: Chrome.line)))
            Spacer(minLength: 0)
            if let progress = page.progress {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) { GTSpinner(size: 12); Text(progress) }
                    GTProgressBar()
                }
            } else if !page.error.isEmpty {
                Text(page.error).lineLimit(2).foregroundColor(.orange).textSelection(.enabled).help(page.error)
            }
            HStack(spacing: 10) {
                Button("Quit", action: page.quit).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start Fresh") { page.select(copy: false) }
                    .help("Skip this one-time import and open an empty native workspace")
                    .disabled(page.progress != nil)
                Button(page.error.isEmpty ? "Import a Copy" : "Retry Import") { page.select(copy: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(page.progress != nil)
            }
        }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: Chrome.panel)).foregroundColor(Color(nsColor: Chrome.text))
            .tint(Color(nsColor: Chrome.accent))
    }
}
