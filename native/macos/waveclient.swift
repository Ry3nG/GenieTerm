// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

struct WaveError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class LocalRequests: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class WaveClient {
    let dataDirectory: URL
    let configDirectory: URL
    var handleRequest: ((String, Any, String) async throws -> Any)?

    private struct Request {
        let continuation: AsyncThrowingStream<Any, Error>.Continuation
        let timeout: Task<Void, Never>
    }

    private struct Observer {
        let scope: String?
        let handle: ([String: Any]) -> Void
    }

    private let secrets: WaveSecrets
    private var secretSource: String?
    private var session: URLSession?
    private let environment = ProcessInfo.processInfo.environment
    private var server: Process?
    private var input: Pipe?
    private var startup: CheckedContinuation<Void, Error>?
    private var connecting: Task<Void, Error>?
    private var recovery: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var key = ""
    private var http = ""
    private var websocket = ""
    private var running = false
    private var requests: [String: Request] = [:]
    private var observers: [String: [UUID: Observer]] = [:]
    private var routes: Set<String> = ["electron"]
    private var announced: Set<String> = []
    private var subscriptions: [String: Set<String>] = [:]
    private var registration: Task<Void, Error>?
    private var needsRegistration = true

    init(profile: URL? = nil) {
        // Keep the native profile folder distinct from 1.x Desktop's lowercase "genieterm" directory
        // on case-insensitive APFS, and preserve 1.8 Native/Preview profiles seamlessly.
        let home = profile ?? environment["GENIETERM_NATIVE_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/GenieTerm Native", isDirectory: true)
        dataDirectory = home.appendingPathComponent("data", isDirectory: true)
        configDirectory = home.appendingPathComponent("config", isDirectory: true)
        let testProfile = environment["GENIETERM_NATIVE_HOME"] != nil && environment["GENIETERM_TEST_SECRETS"] == "1"
        secrets = WaveSecrets(profile: configDirectory, temporary: testProfile)
    }

    func start() async throws {
        if let connecting { return try await connecting.value }
        if socket != nil { return }
        let task = Task {
            if server == nil { try await launch() }
            try Task.checkCancellation()
            guard let session else { throw WaveError("GenieTerm server is disconnected.") }
            var request = try makeRequest(websocket + "/ws?stableid=electron")
            request.timeoutInterval = 15
            let ws = session.webSocketTask(with: request)
            ws.maximumMessageSize = 128 * 1024 * 1024
            socket = ws
            ws.resume()
            listen(ws)
            try await subscribed()
            // The control router binds announcements asynchronously. Calls such as getsecrets
            // can make a reverse RPC immediately, even on the first request after a restart.
            let ready = try await rpc("waitforroute", ["routeid": "electron", "waitms": 5_000], timeoutMS: 6_000)
            guard ready as? Bool == true else { throw WaveError("The native client route is unavailable.") }
            guard socket === ws else { throw WaveError("Disconnected during setup.") }
            running = true
        }
        connecting = task
        do {
            try await task.value
            if connecting == task { connecting = nil }
        } catch {
            if connecting == task {
                connecting = nil
                disconnect(error)
                if !running { stop() }
            }
            throw error
        }
    }

    private func launch() async throws {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let executable = environment["GENIETERM_NATIVE_SERVER"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wavesrv")
        for path in [configDirectory, dataDirectory] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        secretSource = nil
        key = UUID().uuidString + UUID().uuidString
        var env = environment
        env["WAVETERM_AUTH_KEY"] = key
        env["WAVETERM_APP_PATH"] = environment["GENIETERM_NATIVE_APP_PATH"] ?? resources.path
        env["WAVETERM_RESOURCES_PATH"] = resources.path
        env["WAVETERM_ELECTRONEXECPATH"] = Bundle.main.executablePath
        env["WAVETERM_DATA_HOME"] = dataDirectory.path
        env["WAVETERM_CONFIG_HOME"] = configDirectory.path
        env.removeValue(forKey: "WAVETERM_DEV")
        let process = Process()
        let stdin = Pipe(), stderr = Pipe()
        process.executableURL = executable
        process.environment = env
        process.currentDirectoryURL = dataDirectory
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        process.terminationHandler = { [weak self] process in
            Task { @MainActor [weak self] in
                guard let self, self.server === process else { return }
                let error = WaveError("GenieTerm server stopped (\(process.terminationStatus)). Verify that the profile is writable and available.")
                self.server = nil
                self.session?.invalidateAndCancel()
                self.session = nil
                self.input = nil
                self.http = ""
                self.websocket = ""
                self.key = ""
                self.startup?.resume(throwing: error)
                self.startup = nil
                self.disconnect(error)
            }
        }
        try process.run()
        // A restarted service can reuse the same port. Never reuse the old
        // process's connection pool or allow its pending HTTP tasks to survive.
        session = URLSession(configuration: .ephemeral, delegate: LocalRequests(), delegateQueue: nil)
        input = stdin
        server = process
        let deadline = Task {
            try await Task.sleep(nanoseconds: 20_000_000_000)
            if server === process, let pending = startup {
                startup = nil
                pending.resume(throwing: WaveError("Timed out starting the GenieTerm server."))
                process.terminate()
            }
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            startup = continuation
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var buffer = Data()
                var bare: String?
                var starting = true
                while true {
                    let data = stderr.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    buffer.append(data)
                    while let end = buffer.firstIndex(of: 10) {
                        let line = buffer[..<end]
                        // The local RPC client is registered before the listeners start.
                        if starting, line.starts(with: "[wavesrv] wshrouter bind route \"bare:".utf8) {
                            let parts = String(decoding: line, as: UTF8.self).split(separator: "\"")
                            if parts.count >= 3, UUID(uuidString: String(parts[1].dropFirst(5))) != nil {
                                bare = String(parts[1])
                            }
                        }
                        if line.starts(with: "WAVESRV-E".utf8) {
                            let text = String(decoding: line, as: UTF8.self)
                            if text.hasPrefix("WAVESRV-ESTART") { starting = false }
                            Task { @MainActor [weak self, bare] in
                                if self?.server === process {
                                    self?.secretSource = bare
                                    self?.receiveServerLine(text)
                                }
                            }
                        }
                        buffer.removeSubrange(...end)
                    }
                    if buffer.count > 1_000_000 { buffer.removeAll() }
                }
            }
        }
    }

    private func receiveServerLine(_ line: String) {
        if line.hasPrefix("WAVESRV-EVENT:"),
           let payload = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(14).utf8)) as? [String: Any] {
            dispatch(["event": "native:serverevent", "data": payload])
        }
        guard line.hasPrefix("WAVESRV-ESTART "), let startup else { return }
        self.startup = nil
        func address(_ prefix: String) -> String? {
            let start = prefix + "127.0.0.1:"
            guard let token = line.split(separator: " ").first(where: { $0.hasPrefix(start) }),
                  let port = UInt16(token.dropFirst(start.count)), port > 0 else { return nil }
            return "127.0.0.1:\(port)"
        }
        guard let ws = address("ws:"), let web = address("web:") else {
            startup.resume(throwing: WaveError("Invalid GenieTerm server address."))
            return
        }
        http = "http://" + web
        websocket = "ws://" + ws
        startup.resume()
    }

    func stop() {
        running = false
        recovery?.cancel()
        recovery = nil
        connecting?.cancel()
        connecting = nil
        startup?.resume(throwing: CancellationError())
        startup = nil
        disconnect(CancellationError())
        let process = server
        server = nil
        session?.invalidateAndCancel()
        session = nil
        try? input?.fileHandleForWriting.close()
        input = nil
        key = ""
        http = ""
        websocket = ""
        // EOF asks wavesrv to flush the file store and detach durable jobs before releasing the lock.
        if let process, process.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 7) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
        }
    }

    private func disconnect(_ error: Error) {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        registration?.cancel()
        registration = nil
        announced.removeAll()
        subscriptions.removeAll()
        needsRegistration = true
        for id in Array(requests.keys) { finish(id, error: error) }
        guard running, recovery == nil else { return }
        dispatch(["event": "native:disconnected", "data": error.localizedDescription])
        recovery = Task { [weak self] in
            var delay: UInt64 = 300_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self, self.running else { return }
                do {
                    try await self.start()
                    guard !Task.isCancelled else { return }
                    self.recovery = nil
                    self.dispatch(["event": "native:reconnected"])
                    return
                } catch { delay = min(delay * 2, 5_000_000_000) }
            }
        }
    }

    private func makeRequest(_ path: String) throws -> URLRequest {
        guard let url = URL(string: path), url.host == "127.0.0.1", !key.isEmpty else {
            throw WaveError("GenieTerm server is disconnected.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue(key, forHTTPHeaderField: "X-AuthKey")
        return request
    }

    private func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let session, let process = server else { throw WaveError("GenieTerm server is disconnected.") }
        let (data, result) = try await session.data(for: request)
        try Task.checkCancellation()
        guard server === process else { throw CancellationError() }
        guard let response = result as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw WaveError("GenieTerm server returned HTTP \((result as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return (data, response)
    }

    func service(_ service: String, _ method: String, _ args: [Any], uiContext: [String: Any] = [:]) async throws -> Any {
        var request = try makeRequest(http + "/wave/service")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "service": service, "method": method, "args": args, "uicontext": uiContext,
        ])
        let bytes: Data
        do { (bytes, _) = try await fetch(request) }
        catch let error as URLError { throw WaveError("\(service).\(method): \(error.localizedDescription)") }
        let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        guard result["success"] as? Bool == true else {
            throw WaveError(result["error"] as? String ?? "Invalid \(service).\(method) response.")
        }
        for change in result["updates"] as? [[String: Any]] ?? [] {
            guard let type = change["otype"] as? String, let id = change["oid"] as? String else { continue }
            dispatch(["event": "waveobj:update", "scopes": ["\(type):\(id)"], "data": change])
        }
        return result["data"] ?? NSNull()
    }

    func terminalFile(_ block: String, offset: Int) async throws -> (bytes: Data, size: Int, epoch: Int) {
        guard UUID(uuidString: block) != nil else { throw WaveError("Invalid terminal block.") }
        let request = try makeRequest(http + "/wave/file?zoneid=\(block)&name=term&offset=\(offset)")
        let (data, response) = try await fetch(request)
        if response.statusCode == 204 { return (Data(), 0, 0) }
        guard let header = response.value(forHTTPHeaderField: "X-ZoneFileInfo"),
              let raw = Data(base64Encoded: header),
              let info = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let size = info["size"] as? Int, size >= data.count else { throw WaveError("Invalid terminal file metadata.") }
        return (data, size, (info["meta"] as? [String: Any])?["fileepoch"] as? Int ?? 0)
    }

    private func send(_ message: [String: Any], on ws: URLSessionWebSocketTask) async throws {
        guard socket === ws else { throw WaveError("GenieTerm server is disconnected.") }
        let data = try JSONSerialization.data(withJSONObject: ["wscommand": "rpc", "message": message])
        guard data.count <= 10 * 1024 * 1024 else { throw WaveError("Request exceeds the server message limit.") }
        try await ws.send(.data(data))
    }

    private func listen(_ ws: URLSessionWebSocketTask) {
        Task { [weak self] in
            do {
                while let packet = try await Self.readPacket(ws) {
                    guard let self, self.socket === ws else { return }
                    if packet["type"] as? String == "ping" {
                        try await ws.send(.string("{\"type\":\"pong\"}"))
                    } else if let message = packet["data"] as? [String: Any] {
                        self.receive(message, on: ws)
                    }
                }
                throw WaveError("Invalid GenieTerm server packet.")
            } catch {
                if self?.socket === ws { self?.disconnect(error) }
            }
        }
    }

    nonisolated private static func readPacket(_ ws: URLSessionWebSocketTask) async throws -> [String: Any]? {
        let data: Data
        switch try await ws.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: return nil
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func receive(_ message: [String: Any], on ws: URLSessionWebSocketTask) {
        if let id = message["resid"] as? String {
            guard let request = requests[id] else { return }
            if let problem = message["error"] as? String, !problem.isEmpty {
                finish(id, error: WaveError(problem))
                return
            }
            if let value = message["data"] { request.continuation.yield(value) }
            if message["cont"] as? Bool != true { finish(id) }
            return
        }
        guard let command = message["command"] as? String else { return }
        if command == "eventrecv", let event = message["data"] as? [String: Any] {
            dispatch(event)
            return
        }
        let id = message["reqid"] as? String
        Task {
            var response: [String: Any] = [:]
            do {
                guard ws === socket else { return }
                if ["electronencrypt", "electrondecrypt", "networkonline"].contains(command) {
                    guard message["route"] as? String == "electron", let source = message["source"] as? String,
                          source == secretSource || source == "wavesrv" else {
                        throw WaveError("Only the local GenieTerm server may use this operation.")
                    }
                    let data = message["data"] as? [String: Any]
                    switch command {
                    case "electronencrypt":
                        guard let text = data?["plaintext"] as? String else { throw WaveError("Missing plaintext.") }
                        response["data"] = ["ciphertext": try await secrets.encrypt(text), "storagebackend": ""]
                    case "electrondecrypt":
                        guard let text = data?["ciphertext"] as? String else { throw WaveError("Missing ciphertext.") }
                        response["data"] = ["plaintext": try await secrets.decrypt(text), "storagebackend": ""]
                    default: response["data"] = await WaveSecrets.online()
                    }
                } else {
                    guard let handleRequest else { throw WaveError("Unsupported host request \(command).") }
                    var data = message["data"] ?? NSNull()
                    if command == "vdomcreatecontext" || command == "vdomasyncinitiation" {
                        guard let source = message["source"] as? String, !source.isEmpty,
                              var parameters = data as? [String: Any] else { throw WaveError("Missing caller route.") }
                        parameters["_nativeSource"] = source
                        data = parameters
                    }
                    response["data"] = try await handleRequest(command, data, message["route"] as? String ?? "")
                }
            } catch { response["error"] = error.localizedDescription }
            if let id {
                response["resid"] = id
                try? await send(response, on: ws)
            }
        }
    }

    private func finish(_ id: String, error: Error? = nil) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.finish(throwing: error)
    }

    private func cancel(_ id: String, error: Error) {
        guard requests[id] != nil else { return }
        finish(id, error: error)
        if let socket { Task { try? await send(["reqid": id, "cancel": true], on: socket) } }
    }

    func stream(_ command: String, _ data: Any, route: String = "wavesrv",
                timeoutMS: Int = 180_000) -> AsyncThrowingStream<Any, Error> {
        AsyncThrowingStream { continuation in
            guard let ws = socket else {
                continuation.finish(throwing: WaveError("GenieTerm server is disconnected."))
                return
            }
            let id = UUID().uuidString
            let timeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(max(timeoutMS, 1)) * 1_000_000) }
                catch { return }
                self?.cancel(id, error: WaveError("\(command) timed out."))
            }
            requests[id] = Request(continuation: continuation, timeout: timeout)
            continuation.onTermination = { [weak self] outcome in
                if case .cancelled = outcome {
                    Task { @MainActor [weak self] in self?.cancel(id, error: CancellationError()) }
                }
            }
            Task {
                do {
                    if command != "eventsub", command != "eventunsub" { try await subscribed() }
                    guard requests[id] != nil else { return }
                    try await send(["command": command, "data": data, "route": route, "source": "electron",
                                    "reqid": id, "timeout": timeoutMS], on: ws)
                } catch { finish(id, error: error) }
            }
        }
    }

    func rpc(_ command: String, _ data: Any, route: String = "wavesrv", timeoutMS: Int = 180_000) async throws -> Any {
        try Task.checkCancellation()
        var result: Any = NSNull()
        do {
            for try await value in stream(command, data, route: route, timeoutMS: timeoutMS) { result = value }
        } catch let error as URLError { throw WaveError("\(command): \(error.localizedDescription)") }
        try Task.checkCancellation()
        return result
    }

    @discardableResult
    func observe(_ event: String, scope: String? = nil, _ handler: @escaping ([String: Any]) -> Void) -> UUID {
        let id = UUID()
        observers[event, default: [:]][id] = Observer(scope: scope, handle: handler)
        registerChanges()
        return id
    }

    func removeObserver(_ id: UUID) {
        guard let event = observers.first(where: { $0.value[id] != nil })?.key else { return }
        observers[event]?[id] = nil
        if observers[event]?.isEmpty == true { observers[event] = nil }
        registerChanges()
    }

    func registerRoute(_ route: String) {
        routes.insert(route)
        registerChanges()
    }

    func unregisterRoute(_ route: String) {
        guard route != "electron" else { return }
        routes.remove(route)
        registerChanges()
    }

    private func dispatch(_ event: [String: Any]) {
        guard let name = event["event"] as? String, let handlers = observers[name] else { return }
        let scopes = event["scopes"] as? [String] ?? []
        for observer in handlers.values {
            if let scope = observer.scope, !scopes.contains(scope) { continue }
            observer.handle(event)
        }
    }

    private func registerChanges() {
        needsRegistration = true
        guard socket != nil, registration == nil else { return }
        Task { try? await subscribed() }
    }

    func subscribed() async throws {
        guard let ws = socket else { throw WaveError("GenieTerm server is disconnected.") }
        while registration != nil || needsRegistration {
            if registration == nil {
                registration = Task {
                    defer { if socket === ws { registration = nil } }
                    while needsRegistration {
                        needsRegistration = false
                        do { try await updateRoutesAndSubscriptions(ws) }
                        catch {
                            if socket === ws { needsRegistration = true }
                            throw error
                        }
                    }
                }
            }
            try await registration?.value
            guard socket === ws else { throw WaveError("GenieTerm server is disconnected.") }
        }
    }

    private func updateRoutesAndSubscriptions(_ ws: URLSessionWebSocketTask) async throws {
        let desired = routes
        for route in desired.symmetricDifference(announced) {
            let command = desired.contains(route) ? "routeannounce" : "routeunannounce"
            try await send(["route": "$control", "command": command, "source": route, "data": route], on: ws)
            try Task.checkCancellation()
        }
        announced = desired
        var updated: [String: Set<String>] = [:]
        for (name, handlers) in observers where !name.hasPrefix("native:") {
            updated[name] = Set(handlers.values.map { $0.scope ?? "" })
        }
        for name in Set(updated.keys).union(subscriptions.keys) where subscriptions[name] != updated[name] {
            if let scopes = updated[name] {
                let all = scopes.contains("")
                _ = try await rpc("eventsub", ["event": name, "allscopes": all, "scopes": all ? [] : Array(scopes)], timeoutMS: 5_000)
            } else {
                _ = try await rpc("eventunsub", name, timeoutMS: 5_000)
            }
            try Task.checkCancellation()
            subscriptions[name] = updated[name]
        }
    }
}
