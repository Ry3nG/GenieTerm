// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import WebKit

@MainActor
private final class VDomBridge: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    let client: WaveClient
    let blockID: String
    let route: String
    private var renderTask: Task<Void, Never>?
    private var resources: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var closed = false
    var onFailure: ((String) -> Void)?

    init(client: WaveClient, blockID: String, route: String) {
        self.client = client
        self.blockID = blockID
        self.route = route
    }

    func close() {
        closed = true
        renderTask?.cancel()
        resources.values.forEach { $0.cancel() }
        resources.removeAll()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard !closed, message.frameInfo.isMainFrame, renderTask == nil,
              let text = message.body as? String, text.utf8.count <= 8 * 1024 * 1024,
              let update = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? ToolData,
              update["type"] as? String == "frontendupdate", update["blockid"] as? String == blockID,
              (update["rendercontext"] as? ToolData)?["blockid"] as? String == blockID else {
            replyHandler(nil, "Invalid app update.")
            return
        }
        renderTask = Task {
            defer { renderTask = nil }
            do {
                var chunks: [ToolData] = []
                for try await raw in client.stream("vdomrender", update, route: route) {
                    try Task.checkCancellation()
                    guard let chunk = raw as? ToolData, chunk["blockid"] as? String == blockID else {
                        throw WaveError("App response does not match this block.")
                    }
                    chunks.append(chunk)
                }
                try Task.checkCancellation()
                let data = try JSONSerialization.data(withJSONObject: chunks)
                replyHandler(String(decoding: data, as: UTF8.self), nil)
            } catch {
                if !closed { onFailure?(error.localizedDescription) }
                replyHandler(nil, error.localizedDescription)
            }
        }
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        // Each view can fetch assets from its own process. The app's server URL and
        // authentication headers never enter the web process.
        let prefix = "/vdom/" + route.dropFirst(5)
        guard !closed, task.request.httpMethod == "GET", let url = task.request.url, url.host == "assets",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.path.hasPrefix(prefix + "/"), !parts.path.split(separator: "/").contains("..") else {
            task.didFailWithError(WaveError("Invalid app resource."))
            return
        }
        let id = ObjectIdentifier(task)
        let path = String(parts.percentEncodedPath.dropFirst(prefix.count)) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        resources[id] = Task {
            defer { resources.removeValue(forKey: id) }
            do {
                let request: ToolData = ["url": path, "method": "GET", "headers": [:] as [String: String]]
                var started = false
                for try await packet in client.stream("vdomurlrequest", request, route: route) {
                    try Task.checkCancellation()
                    guard let chunk = packet as? ToolData else { throw WaveError("Invalid resource response.") }
                    if !started {
                        let status = chunk["statuscode"] as? Int ?? 200
                        guard (200..<300).contains(status) else { throw WaveError("Resource returned status \(status).") }
                        let headers = chunk["headers"] as? [String: String] ?? [:]
                        let type = headers.first { $0.key.lowercased() == "content-type" }?.value ?? "application/octet-stream"
                        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                       headerFields: ["Content-Type": type, "Access-Control-Allow-Origin": "*"])!
                        task.didReceive(response)
                        started = true
                    }
                    if let body = chunk["body"] as? String, let bytes = Data(base64Encoded: body) { task.didReceive(bytes) }
                }
                try Task.checkCancellation()
                guard started else { throw WaveError("Empty resource response.") }
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        resources.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

@MainActor
final class NativeVDomView: NSView, NativeBlockLifecycle, WKNavigationDelegate {
    private static let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: genie-app:; media-src genie-app:; font-src genie-app:; connect-src genie-app:; form-action 'none'; base-uri 'none'">
        <style>:root{color-scheme:light dark}body{margin:0;font:14px system-ui}#app,.min-h-full{min-height:100vh}.w-full{width:100%}.overflow-auto{overflow:auto}</style>
        <div id="app"></div>
        """
    private let client: WaveClient
    let blockID: String
    private let open: (ToolData) -> Void
    private(set) var route = ""
    var closeEmbedded: ((String) -> Void)?
    private(set) var persist = false
    private var observer: UUID?
    private var reconnect: UUID?
    private var bridge: VDomBridge?
    private var connecting: Task<Void, Never>?
    private let banner = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private(set) var web: WKWebView?
    private var disposed = false
    var message: String { status.stringValue }

    init(client: WaveClient, block: ToolData, open: @escaping (ToolData) -> Void) {
        self.client = client
        blockID = block["oid"] as? String ?? ""
        self.open = open
        super.init(frame: .zero)
        status.lineBreakMode = .byTruncatingTail
        banner.addArrangedSubview(status)
        banner.addArrangedSubview(NSButton(title: "Retry", target: self, action: #selector(start)))
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        addSubview(banner)
        reconnect = client.observe("native:reconnected") { [weak self] _ in self?.start() }
        updateBlock(block)
    }

    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        let height: CGFloat = banner.isHidden ? 0 : 38
        banner.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        web?.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
    }

    func updateBlock(_ block: ToolData) {
        let meta = block["meta"] as? ToolData ?? [:]
        persist = meta["vdom:persist"] as? Bool == true
        let next = meta["vdom:route"] as? String ?? ""
        if next != route || route.isEmpty {
            route = next
            start()
        }
    }

    private func show(_ message: String) {
        status.stringValue = message
        status.toolTip = message
        banner.isHidden = message.isEmpty
        needsLayout = true
    }

    @objc private func start() {
        guard !disposed else { return }
        connecting?.cancel()
        if let observer { client.removeObserver(observer) }
        bridge?.close()
        web?.navigationDelegate = nil
        web?.stopLoading()
        web?.removeFromSuperview()
        web = nil
        guard UUID(uuidString: blockID) != nil, route.hasPrefix("proc:"),
              UUID(uuidString: String(route.dropFirst(5))) != nil else {
            show("No app process is attached.")
            return
        }
        show("Waiting for app process…")
        observer = client.observe("route:down", scope: route) { [weak self] _ in self?.processEnded() }
        connecting = Task {
            do {
                let ready = try await client.rpc("waitforroute", ["routeid": route, "waitms": 4000], timeoutMS: 6000)
                try Task.checkCancellation()
                guard ready as? Bool == true else { show("App process is unavailable."); return }
                try mount()
            } catch {
                if !Task.isCancelled { show(error.localizedDescription) }
            }
        }
    }

    private func mount() throws {
        let override = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_APP_PATH"]
        let resource = override.map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
        let source = try String(contentsOf: resource.appendingPathComponent("vdom.js"), encoding: .utf8)
        let bridge = VDomBridge(client: client, blockID: blockID, route: route)
        self.bridge = bridge
        bridge.onFailure = { [weak self] in self?.show($0) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(bridge, forURLScheme: "genie-app")
        let scripts = config.userContentController
        scripts.addScriptMessageHandler(bridge, contentWorld: .defaultClient, name: "render")
        scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let page = WKWebView(frame: bounds, configuration: config)
        web = page
        page.navigationDelegate = self
        addSubview(page)
        if window?.firstResponder === self { focus() }
        show("")
        page.loadHTMLString(Self.page, baseURL: URL(string: "genie-app://assets/"))
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === web else { return }
        view.callAsyncJavaScript("await GenieVDOM.mount(id, route, ref)", arguments: [
            "id": blockID, "route": route, "ref": UUID().uuidString.lowercased()
        ], in: nil, in: .defaultClient) { [weak self] result in
            if let self, self.web === view, case .failure(let error) = result { self.show(error.localizedDescription) }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if navigationAction.navigationType == .other, ["about:blank", "genie-app://assets/"].contains(url.absoluteString) {
            return .allow
        }
        if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            open(["view": "web", "url": url.absoluteString])
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { show("App view stopped.") }

    func requestUpdate() { web?.evaluateJavaScript("GenieVDOM.requestUpdate()", in: nil, in: .defaultClient, completionHandler: nil) }
    override var acceptsFirstResponder: Bool { true }
    func focus() { window?.makeFirstResponder((web as NSView?) ?? self) }

    private func processEnded() {
        connecting?.cancel()
        bridge?.close()
        web?.evaluateJavaScript("GenieVDOM.finish()", in: nil, in: .defaultClient, completionHandler: nil)
        show("App process ended.")
        if !persist, !disposed {
            let endedRoute = route
            Task {
                guard endedRoute == route, !persist, !disposed else { return }
                if let closeEmbedded { closeEmbedded(endedRoute) }
                else { _ = try? await client.rpc("deleteblock", ["blockid": blockID]) }
            }
        }
    }

    func dispose() {
        disposed = true
        connecting?.cancel()
        bridge?.close()
        if let observer { client.removeObserver(observer) }
        if let reconnect { client.removeObserver(reconnect) }
        web?.navigationDelegate = nil
        web?.stopLoading()
        web?.removeFromSuperview()
        web = nil
    }
}
