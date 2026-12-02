// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

struct FileProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct FileLocation: Equatable, Codable {
    let connection: String
    let path: String

    init(_ path: String, connection: String = "") {
        self.connection = connection == "local" || connection.hasPrefix("local:") ? "" : connection
        let value = path.isEmpty ? "~" : path
        self.path = self.connection.isEmpty
            ? URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path : value
    }

    var local: Bool { connection.isEmpty }
    var url: URL { URL(fileURLWithPath: path) }
    var uri: String { local ? url.absoluteString : "genie://\(connection)/\(path)" }
    var display: String { local ? path : uri }
    var name: String { (path as NSString).lastPathComponent }
    var parent: FileLocation {
        FileLocation(path == "~" ? "~/.." : (path as NSString).deletingLastPathComponent, connection: connection)
    }

    func child(_ name: String) throws -> FileLocation {
        guard !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw FileProblem("Enter a single file name.")
        }
        return FileLocation((path as NSString).appendingPathComponent(name), connection: connection)
    }

    func parse(_ input: String) throws -> FileLocation {
        if input.hasPrefix("genie://") || input.hasPrefix("wsh://") {
            let parts = input.dropFirst(input.hasPrefix("genie://") ? 8 : 6)
                .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let host = parts.first, !host.isEmpty else { throw FileProblem("Enter a connection name.") }
            var path = parts.count == 2 ? String(parts[1]) : "~"
            if !path.hasPrefix("/") && !path.hasPrefix("~") { path = "/" + path }
            return FileLocation(path, connection: String(host))
        }
        if input.hasPrefix("file://"), let url = URL(string: input), url.isFileURL {
            return FileLocation(url.path)
        }
        let path = input.hasPrefix("/") || input.hasPrefix("~") ? input : (self.path as NSString).appendingPathComponent(input)
        return FileLocation(path, connection: connection)
    }

    func block(edit: Bool = false) -> [String: Any] {
        ["view": "preview", "connection": connection, "file": path, "edit": edit]
    }
}

struct FileEntry: Equatable {
    var location: FileLocation
    var directory = false
    var size: Int64 = 0
    var modified: Date?
    var readOnly = false
    var link = false
    var resolved: String?
    var mode: Int?

    init(_ location: FileLocation) { self.location = location }

    init(_ location: FileLocation, info: [String: Any]) throws {
        if let error = info["staterror"] as? String, !error.isEmpty { throw FileProblem(error) }
        directory = info["isdir"] as? Bool == true
        // Some shipped SSH helpers report the enclosing folder in "dir" even for
        // directories. Only "path" identifies the requested item on those hosts.
        if location.path.split(separator: "/").contains(".."), let clean = info["path"] as? String, !clean.isEmpty {
            self.location = FileLocation(clean, connection: location.connection)
        } else {
            self.location = location
        }
        size = (info["size"] as? NSNumber)?.int64Value ?? 0
        modified = (info["modtime"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        readOnly = info["readonly"] as? Bool == true
        mode = (info["mode"] as? NSNumber)?.intValue
        link = (mode ?? 0) & (1 << 27) != 0
    }
}

struct FileConflict: LocalizedError {
    var errorDescription: String? { "The file changed on disk." }
}

struct FileProgress {
    var bytes: Int64 = 0
    var files = 0
    var skipped = 0
}

private enum LocalFiles {
    static let fm = FileManager.default

    static func createStage(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func info(_ location: FileLocation) throws -> FileEntry? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fm.attributesOfItem(atPath: location.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
        var result = FileEntry(location)
        result.link = attributes[.type] as? FileAttributeType == .typeSymbolicLink
        let target = location.url.resolvingSymlinksInPath().path
        result.resolved = target
        let values = result.link ? (try? fm.attributesOfItem(atPath: target)) ?? attributes : attributes
        result.directory = values[.type] as? FileAttributeType == .typeDirectory
        result.size = (values[.size] as? NSNumber)?.int64Value ?? 0
        result.modified = values[.modificationDate] as? Date
        result.mode = (values[.posixPermissions] as? NSNumber)?.intValue
        result.readOnly = !fm.isWritableFile(atPath: target)
        return result
    }

    static func list(_ folder: FileLocation) async throws -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        let urls = try fm.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: keys)
        return try urls.map { url in
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: Set(keys))
            let location = FileLocation(url.path)
            if values?.isSymbolicLink == true, let link = try? info(location) { return link }
            var item = FileEntry(location)
            item.directory = values?.isDirectory == true
            item.size = Int64(values?.fileSize ?? 0)
            item.modified = values?.contentModificationDate
            return item
        }
    }

    static func read(_ location: FileLocation, limit: Int, offset: Int64 = 0) async throws -> Data {
        let url = location.url.resolvingSymlinksInPath()
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw FileProblem("Choose a regular file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if offset > 0 { try file.seek(toOffset: UInt64(offset)) }
        return try file.read(upToCount: limit) ?? Data()
    }

    static func save(_ location: FileLocation, bytes: Data, baseline: FileEntry?, original: Data?, force: Bool) async throws {
        let destination = location.url.resolvingSymlinksInPath()
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".genie-save-" + UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let writer = try createStage(stage)
        try writer.write(contentsOf: bytes)
        try writer.close()
        let current = try info(location)
        if !force {
            guard current == baseline else { throw FileConflict() }
            if let original, try await read(location, limit: original.count + 1) != original { throw FileConflict() }
        }
        try Task.checkCancellation()
        if let current {
            guard !current.directory && !current.readOnly else { throw FileProblem("The file is read-only.") }
            guard current.resolved == destination.path else { throw FileConflict() }
            // Replace the symlink target and keep the existing file's permissions and metadata.
            _ = try fm.replaceItemAt(destination, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: destination)
        }
    }

    static func copy(_ source: URL, to stage: URL, update: @Sendable (FileProgress) -> Void) async throws {
        var progress = FileProgress()
        var lastUpdate = Date.distantPast
        func notify() {
            guard Date().timeIntervalSince(lastUpdate) >= 0.1 else { return }
            update(progress)
            lastUpdate = Date()
        }
        func visit(_ src: URL, _ dst: URL) throws {
            try Task.checkCancellation()
            let attributes = try fm.attributesOfItem(atPath: src.path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                try fm.createDirectory(at: dst, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                for name in try fm.contentsOfDirectory(atPath: src.path) {
                    try visit(src.appendingPathComponent(name), dst.appendingPathComponent(name))
                }
            case .typeSymbolicLink:
                try fm.copyItem(at: src, to: dst)
                progress.files += 1
                notify()
                return
            case .typeRegular:
                if clonefile(src.path, dst.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                    progress.bytes += (attributes[.size] as? NSNumber)?.int64Value ?? 0
                    progress.files += 1
                    notify()
                    return
                }
                let reader = try FileHandle(forReadingFrom: src)
                defer { try? reader.close() }
                let writer = try createStage(dst)
                while let data = try reader.read(upToCount: 1 << 20), !data.isEmpty {
                    try Task.checkCancellation()
                    try writer.write(contentsOf: data)
                    progress.bytes += Int64(data.count)
                    notify()
                }
                try writer.close()
                progress.files += 1
            default:
                throw FileProblem("Cannot copy special file \(src.lastPathComponent).")
            }
            if copyfile(src.path, dst.path, nil, UInt32(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            notify()
        }
        try visit(source, stage)
        update(progress)
    }

    static func removeStaging(_ url: URL) async { try? fm.removeItem(at: url) }
}

@MainActor
final class NativeFileStore {
    static let editLimit = 10 * 1024 * 1024
    static let pageSize: Int64 = 64 * 1024
    let client: WaveClient

    init(client: WaveClient) { self.client = client }

    func connect(_ location: FileLocation) async throws {
        if !location.local { _ = try await client.rpc("connensure", ["connname": location.connection]) }
    }

    func stat(_ location: FileLocation) async throws -> FileEntry? {
        if location.local { return try await Task.detached { try LocalFiles.info(location) }.value }
        guard let info = try await client.rpc("fileinfo", ["info": ["path": location.uri]]) as? [String: Any] else {
            throw FileProblem("Invalid file response.")
        }
        if info["notfound"] as? Bool == true { return nil }
        return try FileEntry(location, info: info)
    }

    func list(_ folder: FileLocation) async throws -> [FileEntry] {
        var entries: [FileEntry] = []
        if folder.local {
            entries = try await LocalFiles.list(folder)
        } else {
            let stream = client.stream("fileliststream", ["path": folder.uri])
            for try await chunk in stream {
                for info in (chunk as? [String: Any])?["fileinfo"] as? [[String: Any]] ?? [] {
                    guard let name = info["name"] as? String, ![".", ".."].contains(name) else { continue }
                    let child = try folder.child(name)
                    var entry = (try? FileEntry(child, info: info)) ?? FileEntry(child)
                    entry.location = child
                    entries.append(entry)
                }
            }
        }
        try Task.checkCancellation()
        return await Self.sorted(entries)
    }

    nonisolated static func sorted(_ entries: [FileEntry]) async -> [FileEntry] {
        entries.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.location.name.localizedStandardCompare($1.location.name) == .orderedAscending
        }
    }

    func readRange(_ file: FileLocation, offset: Int64, size: Int) async throws -> Data {
        if file.local { return try await LocalFiles.read(file, limit: size, offset: offset) }
        let request: [String: Any] = ["info": ["path": file.uri], "at": ["offset": offset, "size": Int64(size)]]
        guard let result = try await client.rpc("fileread", request) as? [String: Any],
              let info = result["info"] as? [String: Any], info["notfound"] as? Bool != true,
              let data = Data(base64Encoded: result["data64"] as? String ?? "") else {
            throw FileProblem("Cannot read \(file.path).")
        }
        return data
    }

    func page(_ entry: FileEntry, index: Int64) async throws -> String? {
        try await textPage(entry, index: index)?.text
    }

    static func utf8Text(_ data: Data) -> String? {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return nil }
        // Foundation consumes a leading BOM. Keep it so search offsets and
        // subsequent edits refer to the exact bytes read from the file.
        return data.starts(with: [0xef, 0xbb, 0xbf]) ? String(decoding: data, as: UTF8.self) : text
    }

    // A search can extend the visible text just far enough to show a whole match.
    func textPage(_ entry: FileEntry, index: Int64, through matchEnd: Int64 = 0) async throws -> (text: String, offset: Int64)? {
        guard index >= 0 && index <= (entry.size - 1) / Self.pageSize else { throw FileProblem("Invalid page.") }
        let offset = index * Self.pageSize
        // The page containing a UTF-8 scalar's first byte owns all its continuation bytes.
        let size = min(2 * Self.pageSize, max(Self.pageSize, matchEnd - offset))
        let count = Int(min(entry.size - offset, size + 3))
        let bytes = try await readRange(entry.location, offset: offset, size: count)
        guard bytes.count == count else { throw FileConflict() }
        var start = 0
        var end = min(Int(size), count)
        while offset > 0 && start < min(end, 3) && bytes[start] & 0xc0 == 0x80 { start += 1 }
        while end < count && bytes[end] & 0xc0 == 0x80 { end += 1 }
        let slice = bytes[start..<end]
        guard let text = Self.utf8Text(slice) else { return nil }
        return (text, offset + Int64(start))
    }

    func read(_ entry: FileEntry) async throws -> Data {
        guard entry.size <= Self.editLimit, !entry.directory else { throw FileProblem("The editor supports files up to 10 MB.") }
        let data: Data
        if entry.location.local {
            data = try await LocalFiles.read(entry.location, limit: Self.editLimit + 1)
        } else {
            data = try await readRange(entry.location, offset: 0, size: max(1, Int(entry.size)))
        }
        guard data.count == entry.size else { throw FileConflict() }
        return data
    }

    func save(_ location: FileLocation, bytes: Data, baseline: FileEntry?, original: Data?, force: Bool = false) async throws {
        guard bytes.count <= Self.editLimit else { throw FileProblem("The editor supports files up to 10 MB.") }
        if location.local {
            try await LocalFiles.save(location, bytes: bytes, baseline: baseline, original: original, force: force)
            return
        }
        let current = try await stat(location)
        if !force {
            guard current == baseline else { throw FileConflict() }
            if let current, let original, try await read(current) != original { throw FileConflict() }
        }
        if current?.directory == true || current?.readOnly == true { throw FileProblem("The file is read-only.") }
        // filewrite can fall back to truncating in place. Only write to a private
        // stage, then publish using the copy RPC's atomic replacement path.
        let stage = try location.parent.child(".genie-save-" + UUID().uuidString)
        do {
            if bytes.count > 3 * 1024 * 1024 {
                // Stream uploads that could exceed the base64/JSON request limit.
                let local = FileLocation(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
                try await LocalFiles.save(local, bytes: bytes, baseline: nil, original: nil, force: false)
                defer { try? FileManager.default.removeItem(at: local.url) }
                _ = try await client.rpc("filecopy", ["srcuri": local.uri, "desturi": stage.uri])
            } else {
                _ = try await client.rpc("filewrite", ["info": ["path": stage.uri, "mode": 0o600], "data64": bytes.base64EncodedString()])
            }
            guard try await stat(stage)?.size == Int64(bytes.count) else { throw FileProblem("Incomplete upload.") }
            try await publish(stage, to: location, replacing: current)
        } catch {
            await removeStage(stage)
            throw error
        }
    }

    func create(_ file: FileLocation, directory: Bool) async throws {
        guard try await stat(file) == nil else { throw FileProblem("“\(file.name)” already exists.") }
        if !directory { return try await save(file, bytes: Data(), baseline: nil, original: nil) }
        if file.local {
            try await Task.detached { try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false) }.value
        } else {
            _ = try await client.rpc("filemkdir", ["info": ["path": file.uri]])
        }
    }

    func rename(_ file: FileLocation, to destination: FileLocation) async throws {
        if file == destination { return }
        guard file.connection == destination.connection else { throw FileProblem("Choose a name on the same connection.") }
        if file.local {
            try await Task.detached { try FileManager.default.moveItem(at: file.url, to: destination.url) }.value
        } else {
            _ = try await client.rpc("filemove", ["srcuri": file.uri, "desturi": destination.uri, "opts": ["recursive": true]])
        }
    }

    func delete(_ file: FileLocation) async throws {
        guard !["", "/", ".", "..", "~"].contains(file.name) else { throw FileProblem("Choose an item to delete.") }
        if file.local {
            try await Task.detached { try FileManager.default.trashItem(at: file.url, resultingItemURL: nil) }.value
        } else {
            _ = try await client.rpc("filedelete", ["path": file.uri, "recursive": true])
        }
    }

    func uniqueName(_ destination: FileLocation, directory: Bool) async throws -> FileLocation {
        let ext = directory ? "" : (destination.name as NSString).pathExtension
        let base = ext.isEmpty ? destination.name : (destination.name as NSString).deletingPathExtension
        var number = 2
        while true {
            try Task.checkCancellation()
            let name = "\(base) \(number)" + (ext.isEmpty ? "" : "." + ext)
            let candidate = try destination.parent.child(name)
            if try await stat(candidate) == nil { return candidate }
            number += 1
        }
    }

    private func removeStage(_ stage: FileLocation) async {
        if stage.local { await LocalFiles.removeStaging(stage.url) }
        else {
            await Task { _ = try? await client.rpc("filedelete", ["path": stage.uri, "recursive": true]) }.value
        }
    }

    private func publish(_ stage: FileLocation, to destination: FileLocation, replacing: FileEntry?) async throws {
        try Task.checkCancellation()
        guard try await stat(destination) == replacing else { throw FileConflict() }
        try Task.checkCancellation()
        if replacing == nil {
            try await rename(stage, to: destination)
        } else if destination.local {
            _ = try FileManager.default.replaceItemAt(destination.url, withItemAt: stage.url)
        } else {
            _ = try await client.rpc("filecopy", ["srcuri": stage.uri, "desturi": destination.uri,
                                                   "opts": ["overwrite": true, "timeout": 3_600_000]], timeoutMS: 3_600_000)
            await removeStage(stage)
        }
    }

    @discardableResult
    func copy(_ source: FileEntry, to destination: FileLocation, replacing: FileEntry?,
              update: @escaping @Sendable (FileProgress) -> Void) async throws -> Int {
        var skipped = 0
        let from = source.location
        let sourcePath = from.local ? from.url.resolvingSymlinksInPath().path : (from.path as NSString).standardizingPath
        let targetPath = destination.local ? destination.url.resolvingSymlinksInPath().path : (destination.path as NSString).standardizingPath
        if from.connection == destination.connection {
            guard sourcePath != targetPath, !source.directory || !targetPath.hasPrefix(sourcePath + "/"),
                  sourcePath != "/" else { throw FileProblem("Choose a different destination.") }
        }
        if let replacing, source.directory || replacing.directory || replacing.link {
            throw FileProblem("Choose a new name for this item.")
        }
        let stage = try destination.parent.child(".genie-copy-" + UUID().uuidString)
        do {
            if destination.local && from.local {
                try await LocalFiles.copy(from.url, to: stage.url, update: update)
            } else if destination.local && source.directory {
                var finished = false
                let stream = client.stream("filedownloaddirectory", ["srcuri": from.uri, "destpath": stage.path], timeoutMS: 3_600_000)
                for try await chunk in stream {
                    guard let info = chunk as? [String: Any] else { continue }
                    skipped = info["filesskipped"] as? Int ?? 0
                    update(FileProgress(bytes: (info["bytestransferred"] as? NSNumber)?.int64Value ?? 0,
                                        files: info["filescompleted"] as? Int ?? 0, skipped: skipped))
                    finished = info["done"] as? Bool == true
                }
                try Task.checkCancellation()
                guard finished else { throw FileProblem("Folder download ended before completion.") }
            } else if destination.local {
                try await download(source, stage: stage, update: update)
            } else {
                let request: [String: Any] = ["srcuri": from.uri, "desturi": stage.uri,
                                              "opts": ["recursive": true, "timeout": 3_600_000]]
                _ = try await client.rpc("filecopy", request, timeoutMS: 3_600_000)
            }
            try await publish(stage, to: destination, replacing: replacing)
            return skipped
        } catch {
            await removeStage(stage)
            throw error
        }
    }

    private func download(_ source: FileEntry, stage: FileLocation, update: @Sendable (FileProgress) -> Void) async throws {
        let file = try LocalFiles.createStage(stage.url)
        defer { try? file.close() }
        var written: Int64 = 0
        while written < source.size {
            try Task.checkCancellation()
            let count = Int(min(1 << 20, source.size - written))
            let data = try await readRange(source.location, offset: written, size: count)
            guard data.count == count else { throw FileProblem("Incomplete file download.") }
            try await Task.detached { try file.write(contentsOf: data) }.value
            written += Int64(count)
            update(FileProgress(bytes: written, files: written == source.size ? 1 : 0))
        }
        guard try await stat(source.location) == source else { throw FileConflict() }
        if let mode = source.mode {
            try FileManager.default.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: stage.path)
        }
    }
}
