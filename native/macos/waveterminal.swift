// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

// The server owns the block and its PTY. Closing a view only detaches its reader.
@MainActor
final class WaveTerminal {
    var effects: ((Bool, String?) -> Void)?
    private let client: WaveClient
    private let tabID: String
    private let blockID: String
    private var terminal: UnsafeMutableRawPointer?
    private var cols: UInt16
    private var rows: UInt16
    private(set) var replayingSavedSize = false
    private var block: [String: Any] = [:]
    private var observers: [UUID] = []
    private var attach: Task<Void, Error>?
    private var load: Task<Void, Error>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var resizeDebounce: Task<Void, Never>?
    private var offset = 0
    private var epoch = 0
    private var held: [[String: Any]] = []
    private var inputQueue = Data()
    private var sizeChanged = false
    private var running = false
    private var statusVersion = 0
    private var jobVersion = 0
    private var jobStatus: String?
    private var helperReady = false
    private var connection: String { (block["meta"] as? [String: Any])?["connection"] as? String ?? "" }
    private var size: [String: Int] { ["cols": Int(cols), "rows": Int(rows)] }

    init(client: WaveClient, tabID: String, blockID: String, terminal: UnsafeMutableRawPointer,
         cols: UInt16, rows: UInt16) {
        self.client = client
        self.tabID = tabID
        self.blockID = blockID
        self.terminal = terminal
        self.cols = min(max(cols, 2), 1024)
        self.rows = min(max(rows, 1), 512)
    }

    func start() async throws {
        guard terminal != nil, observers.isEmpty else { return }
        let scope = "block:" + blockID
        observers = [
            client.observe("blockfile", scope: scope) { [weak self] in
                if let file = $0["data"] as? [String: Any], file["filename"] as? String == "term" {
                    self?.receiveFile(file)
                }
            },
            client.observe("controllerstatus", scope: scope) { [weak self] in
                self?.controllerStatus($0["data"] as? [String: Any])
            },
            client.observe("block:jobstatus", scope: scope) { [weak self] in
                self?.updateJob($0["data"] as? [String: Any])
            },
            client.observe("waveobj:update", scope: scope) { [weak self] in
                if let change = $0["data"] as? [String: Any], let obj = change["obj"] as? [String: Any] {
                    self?.block = obj
                }
            },
            client.observe("connchange") { [weak self] in
                if let status = $0["data"] as? [String: Any] { self?.connectionChanged(status) }
            },
            client.observe("native:disconnected") { [weak self] _ in
                self?.pause()
                self?.status("Reconnecting to GenieTerm…")
            },
            client.observe("native:reconnected") { [weak self] _ in
                Task { try? await self?.connect(explicit: false) }
            },
        ]
        try await connect(explicit: false)
    }

    func reconnect() async throws { try await connect(explicit: true) }

    private func pause() {
        attach?.cancel()
        attach = nil
        load?.cancel()
        load = nil
        writer?.cancel()
        writer = nil
        resizeDebounce?.cancel()
        resizeDebounce = nil
        inputQueue = Data()
        held.removeAll()
        running = false
        statusVersion = 0
        jobVersion = 0
        jobStatus = nil
        helperReady = false
    }

    func close() {
        terminal = nil
        pause()
        deadline?.cancel()
        deadline = nil
        for id in observers { client.removeObserver(id) }
        observers.removeAll()
    }

    private func connect(explicit: Bool) async throws {
        guard terminal != nil else { return }
        if let attach { return try await attach.value }
        let job = Task {
            try await client.subscribed()
            let object = try await client.service("object", "GetObject", ["block:" + blockID])
            guard let object = object as? [String: Any] else { throw WaveError("Terminal block was removed.") }
            block = object
            try await restore(replay: true).value
            try Task.checkCancellation()
            let current = try await client.service("block", "GetControllerStatus", [blockID]) as? [String: Any]
            let process = current?["shellprocstatus"] as? String
            let meta = block["meta"] as? [String: Any] ?? [:]
            let manual = meta["controller"] as? String == "cmd" && meta["cmd:runonstart"] as? Bool == false
                && meta["cmd:runonce"] as? Bool != true && process != "running"
                && (block["jobid"] as? String ?? "").isEmpty
            if !explicit, process == "done" {
                controllerStatus(current)
                return
            }
            if manual && !explicit {
                status("Choose Reconnect to run this command.")
                return
            }
            if !connection.isEmpty && connection != "local" {
                _ = try await client.rpc("connensure", ["connname": connection, "logblockid": blockID])
            }
            _ = try await client.rpc("controllerresync", [
                "tabid": tabID, "blockid": blockID, "rtopts": ["termsize": size], "forcerestart": manual && explicit,
            ])
            sizeChanged = true
            if !connection.isEmpty && connection != "local" {
                let job = try await client.rpc("blockjobstatus", blockID) as? [String: Any]
                updateJob(job)
                if explicit, jobStatus == "disconnected", let jobID = job?["jobid"] as? String {
                    _ = try await client.rpc("jobcontrollerreconnectjob", jobID)
                }
            }
            controllerStatus(try await client.service("block", "GetControllerStatus", [blockID]) as? [String: Any])
        }
        attach = job
        defer { if attach == job { attach = nil; writeNext() } }
        do { try await job.value }
        catch {
            if attach == job { status(error.localizedDescription) }
            throw error
        }
    }

    private func status(_ message: String?) {
        guard let terminal else { return }
        gt_status(terminal, message)
    }

    private func controllerStatus(_ data: [String: Any]?) {
        guard let data, let version = data["version"] as? Int, version >= statusVersion else { return }
        statusVersion = version
        switch data["shellprocstatus"] as? String {
        case "running":
            running = true
            if jobStatus == nil || jobStatus == "connected" { status(nil); writeNext() }
        case "done":
            running = false
            inputQueue.removeAll()
            if jobStatus != "done" { status("Shell exited (\(data["shellprocexitcode"] as? Int ?? 0))") }
        default: running = false
        }
    }

    private func updateJob(_ data: [String: Any]?) {
        guard let data, let version = data["versionts"] as? Int, version >= jobVersion else { return }
        jobVersion = version
        jobStatus = data["status"] as? String
        switch jobStatus {
        case "connected":
            running = true
            sizeChanged = true
            status(nil)
            writeNext()
        case "disconnected":
            status("Remote session disconnected")
        case "done":
            running = false
            status(data["startuperror"] as? String ?? "Shell exited (\(data["cmdexitcode"] as? Int ?? 0))")
        default: break
        }
    }

    private func connectionChanged(_ data: [String: Any]) {
        guard !connection.isEmpty, data["connection"] as? String == connection else { return }
        let connected = data["status"] as? String == "connected"
        let hasHelper = connected && data["wshenabled"] as? Bool == true
        let helperStarted = !helperReady && hasHelper
        helperReady = hasHelper
        if connected, !running || helperStarted {
            Task { try? await connect(explicit: false) }
        } else if data["status"] as? String == "disconnected" || data["status"] as? String == "error" {
            running = false
            inputQueue.removeAll()
            status(data["error"] as? String ?? "Remote session disconnected")
        }
    }

    func input(_ bytes: Data) {
        guard terminal != nil else { return }
        inputQueue.append(bytes)
        writeNext()
    }

    func resize(cols: UInt16, rows: UInt16) {
        let nextCols = min(max(cols, 2), 1024)
        let nextRows = min(max(rows, 1), 512)
        guard nextCols != self.cols || nextRows != self.rows else { return }
        self.cols = nextCols
        self.rows = nextRows
        resizeDebounce?.cancel()
        resizeDebounce = Task { [weak self] in
            // Coalesce rapid live split/window resizes so interactive shells
            // (especially remote bash/readline over SSH) receive one settled SIGWINCH.
            try? await Task.sleep(nanoseconds: 75_000_000)
            guard !Task.isCancelled, let self else { return }
            self.sizeChanged = true
            self.writeNext()
        }
    }

    private var writable: Bool {
        terminal != nil && attach == nil && running && (jobStatus == nil || jobStatus == "connected")
    }

    private func writeNext() {
        guard writer == nil, writable, sizeChanged || !inputQueue.isEmpty else { return }
        writer = Task {
            defer { if !Task.isCancelled { writer = nil } }
            while writable, !Task.isCancelled {
                var args: [String: Any] = ["blockid": blockID]
                if sizeChanged {
                    sizeChanged = false
                    args["termsize"] = size
                } else if !inputQueue.isEmpty {
                    let chunk = inputQueue.prefix(64 * 1024)
                    args["inputdata64"] = chunk.base64EncodedString()
                    inputQueue.removeFirst(chunk.count)
                } else { return }
                do { _ = try await client.rpc("controllerinput", args) }
                catch {
                    guard !Task.isCancelled else { return }
                    inputQueue.removeAll()
                    status(error.localizedDescription)
                    return
                }
            }
        }
    }

    private func receiveFile(_ event: [String: Any]) {
        if load != nil || block.isEmpty {
            // While a slow history request is in flight, the circular file can
            // supply older appends by offset. Keep the most recent packets.
            if held.count == 256 { held.removeFirst(128) }
            held.append(event)
        } else if !apply(event) {
            held.append(event)
            _ = restore(replay: false)
        }
    }

    private func reset(_ nextEpoch: Int) {
        offset = 0
        epoch = nextEpoch
        deadline?.cancel()
        deadline = nil
        if let terminal { gt_reset(terminal, cols, rows) }
    }

    private func apply(_ event: [String: Any]) -> Bool {
        let incoming = event["fileepoch"] as? Int ?? 0
        guard incoming >= epoch else { return true }
        switch event["fileop"] as? String {
        case "truncate":
            // A delayed truncate for this epoch must not erase a newer append.
            if incoming == 0 || incoming > epoch { reset(incoming) }
        case "append":
            let start = event["offset"] as? Int ?? (incoming == epoch ? offset : 0)
            guard start >= 0, let text = event["data64"] as? String, let bytes = Data(base64Encoded: text),
                  start <= Int.max - bytes.count else { return true }
            if incoming > epoch { reset(incoming) }
            guard start <= offset else { return false }
            let overlap = offset - start
            if overlap < bytes.count {
                feed(bytes.dropFirst(overlap), replay: false)
                offset = start + bytes.count
            }
        default: break
        }
        return true
    }

    private func restore(replay: Bool) -> Task<Void, Error> {
        if let load { return load }
        let job = Task {
            defer { if !Task.isCancelled { load = nil } }
            do {
                // Hold WPS packets while reading history. Their offsets may overlap the HTTP response.
                try await readFile(replay: replay)
                while !held.isEmpty {
                    let events = held
                    held.removeAll()
                    for event in events where !apply(event) {
                        try await readFile(replay: false)
                        guard apply(event) else { throw WaveError("Unable to recover a gap in terminal output.") }
                    }
                }
            } catch {
                if !Task.isCancelled { status(error.localizedDescription) }
                throw error
            }
        }
        load = job
        return job
    }

    private func readFile(replay: Bool) async throws {
        let requested = offset
        var file: (bytes: Data, size: Int, epoch: Int)
        do {
            file = try await client.terminalFile(blockID, offset: requested)
        } catch {
            try Task.checkCancellation()
            // A truncate racing this request can put the offset beyond EOF.
            guard requested > 0 else { throw error }
            file = try await client.terminalFile(blockID, offset: 0)
        }
        if file.epoch != epoch || offset > file.size {
            if requested > 0 { file = try await client.terminalFile(blockID, offset: 0) }
            reset(file.epoch)
        }
        let start = file.size - file.bytes.count
        if offset < start {
            // Circular storage has discarded the gap. Reset partial escapes before the retained tail.
            reset(file.epoch)
            offset = start
        }
        // Bytes also present in a live WPS packet are drained by apply(), so a
        // query emitted during attach still gets its reply exactly once.
        let liveStart = held.compactMap { event -> Int? in
            guard event["fileop"] as? String == "append", (event["fileepoch"] as? Int ?? 0) == epoch,
                  let position = event["offset"] as? Int, position >= offset else { return nil }
            return position
        }.min() ?? file.size
        let count = replay ? min(liveStart, file.size) - offset : file.size - offset
        let bytes = file.bytes.dropFirst(offset - start).prefix(count)
        // Cursor-addressed programs and zsh's right-margin prompt overwrite
        // depend on the recorded width. Reflow only after their redraws finish.
        if replay, offset == start, !bytes.isEmpty, let terminal,
           let runtime = block["runtimeopts"] as? [String: Any],
           let saved = runtime["termsize"] as? [String: Int],
           let width = saved["cols"], (2...1024).contains(width),
           let height = saved["rows"], (1...512).contains(height) {
            replayingSavedSize = true
            gt_resize(terminal, UInt16(width), UInt16(height))
        }
        defer {
            if replayingSavedSize, let terminal {
                replayingSavedSize = false
                gt_resize(terminal, cols, rows)
            }
        }
        for part in stride(from: bytes.startIndex, to: bytes.endIndex, by: 128 * 1024) {
            let end = min(part + 128 * 1024, bytes.endIndex)
            feed(bytes[part..<end], replay: replay)
            offset += end - part
            if end != bytes.endIndex { await Task.yield(); try Task.checkCancellation() }
        }
    }

    private func feed(_ data: Data, replay: Bool) {
        guard let terminal else { return }
        var reply = Data()
        let wait = withUnsafeMutablePointer(to: &reply) { target in
            data.withUnsafeBytes { bytes in
                gt_feed(terminal, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, UInt64(clamping: epoch), UInt64(clamping: offset),
                        replay ? nil : { context, bytes, count in
                            guard let context, let bytes else { return }
                            context.assumingMemoryBound(to: Data.self).pointee = Data(bytes: bytes, count: count)
                        }, target)
            }
        }
        if !reply.isEmpty { input(reply) }
        var bell: UInt8 = 0
        let clip = gt_effects(terminal, &bell)
        if !replay && (clip != nil || bell != 0) {
            effects?(bell != 0, clip.map { String(cString: $0) })
        }
        if let clip { gt_free_string(clip) }
        if let commands = gt_take_commands(terminal) {
            if !replay { saveCommands(client, block: block, json: String(cString: commands)) }
            gt_free_string(commands)
        }
        deadline?.cancel()
        deadline = nil
        if wait >= 0 {
            deadline = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000) }
                catch { return }
                self?.feed(Data(), replay: replay)
            }
        }
    }
}
