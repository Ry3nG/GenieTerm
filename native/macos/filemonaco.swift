// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import WebKit

@MainActor
private final class EditorAssets: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
    private static let files = ["main.js", "main.css", "common.js", "json.js", "html.js", "css.js", "typescript.js"]
    private static let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src genie-editor:; worker-src blob:; style-src 'unsafe-inline' genie-editor:; font-src data:; img-src data:; connect-src genie-editor:; form-action 'none'; base-uri 'none'">
        <link rel="stylesheet" href="main.css">
        <style>:root { color-scheme: light dark } html,body,#editor { margin:0; width:100%; height:100%; overflow:hidden; background:transparent } @media (prefers-color-scheme: dark) { html,body,#editor { background:#111216 } }</style>
        <div id="editor"></div><script src="main.js"></script>
        """
    weak var view: AdvancedEditor?
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard task.request.httpMethod == "GET", let url = task.request.url, url.host == "assets",
              url.path == "/" || Self.files.contains(String(url.path.dropFirst())) else {
            task.didFailWithError(FileProblem("Unknown editor resource."))
            return
        }
        let id = ObjectIdentifier(task)
        loads[id] = Task {
            defer { loads[id] = nil }
            do {
                let data: Data
                let mime: String
                if url.path == "/" {
                    mime = "text/html"
                    data = Data(Self.page.utf8)
                } else {
                    mime = url.pathExtension == "css" ? "text/css" : "text/javascript"
                    let override = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_APP_PATH"]
                    let root = override.map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
                    let path = root.appendingPathComponent("editor/" + url.lastPathComponent + ".deflate")
                    data = try await Task.detached {
                        let compressed = try Data(contentsOf: path)
                        return try (compressed as NSData).decompressed(using: .zlib) as Data
                    }.value
                }
                guard !Task.isCancelled else { return }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": mime + "; charset=utf-8"])!
                task.didReceive(response)
                task.didReceive(data)
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { loads.removeValue(forKey: ObjectIdentifier(task))?.cancel() }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        view?.receive(body)
    }
}

@MainActor
final class AdvancedEditor: WKWebView, WKNavigationDelegate {
    private static let page = URL(string: "genie-editor://assets/")!
    private var initialLoad: CheckedContinuation<Void, Error>?
    private var mounted = false
    private var pendingSettings: [String: Any]?
    private var sequence = 0
    private let buffer: NSMutableString
    var text: String { buffer as String }
    var onEdit: (() -> Void)?
    var onSave: (() -> Void)?
    var onTermination: (() -> Void)?

    init(text: String) {
        buffer = NSMutableString(string: text)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let assets = EditorAssets()
        config.setURLSchemeHandler(assets, forURLScheme: "genie-editor")
        config.userContentController.add(assets, name: "editor")
        super.init(frame: .zero, configuration: config)
        setValue(false, forKey: "drawsBackground")
        assets.view = self
        navigationDelegate = self
    }
    required init?(coder: NSCoder) { nil }

    func start(name: String, settings: [String: Any], selection: NSRange) async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            initialLoad = waiter
            load(URLRequest(url: Self.page))
        }
        let initial = pendingSettings ?? settings
        pendingSettings = nil
        let ready = try await callAsyncJavaScript("return mountEditor(text, name, options, start, end)", arguments: [
            "text": text, "name": name, "options": Self.options(initial),
            "start": selection.location, "end": NSMaxRange(selection)
        ], in: nil, contentWorld: .page)
        guard ready as? Bool == true else { throw FileProblem("Use the basic editor to preserve this file’s line endings.") }
        mounted = true
        if let latest = pendingSettings {
            pendingSettings = nil
            configure(latest)
        }
    }

    func dispose() {
        mounted = false
        pendingSettings = nil
        initialLoad?.resume(throwing: CancellationError())
        initialLoad = nil
        navigationDelegate = nil
        configuration.userContentController.removeScriptMessageHandler(forName: "editor")
        stopLoading()
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        initialLoad != nil && action.targetFrame?.isMainFrame == true && action.request.url == Self.page ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        initialLoad?.resume()
        initialLoad = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        initialLoad?.resume(throwing: error)
        initialLoad = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        dispose()
        onTermination?()
    }

    // Mirror changes for process recovery. Save and mode changes use an acknowledged
    // full snapshot, so a final keystroke in flight cannot be lost.
    fileprivate func receive(_ body: [String: Any]) {
        if body["save"] as? Bool == true { onSave?(); return }
        guard let next = body["sequence"] as? Int, next > sequence else { return }
        onEdit?()
        if let value = body["text"] as? String {
            buffer.setString(value)
        } else {
            guard next == sequence + 1, let edits = body["changes"] as? [[String: Any]] else { return }
            for edit in edits {
                guard let offset = edit["offset"] as? Int, offset >= 0, offset <= buffer.length,
                      let length = edit["length"] as? Int, length >= 0, length <= buffer.length - offset,
                      let value = edit["text"] as? String else { return }
                buffer.replaceCharacters(in: NSRange(location: offset, length: length), with: value)
            }
        }
        sequence = next
    }

    func snapshot(freeze: Bool = false) async throws -> NSRange {
        let value = try await callAsyncJavaScript("return snapshot(freeze)", arguments: ["freeze": freeze], in: nil, contentWorld: .page)
        guard let body = value as? [String: Any], let text = body["text"] as? String, let next = body["sequence"] as? Int,
              let start = body["start"] as? Int, let end = body["end"] as? Int else {
            throw FileProblem("Finish composing text and try again.")
        }
        if next >= sequence { buffer.setString(text); sequence = next }
        let location = max(0, min(start, buffer.length))
        return NSRange(location: location, length: max(location, min(end, buffer.length)) - location)
    }

    private static func options(_ settings: [String: Any]) -> [String: Any] {
        ["fontSize": max(8, min(48, settings["editor:fontsize"] as? Double ?? 13)),
         "minimap": ["enabled": settings["editor:minimapenabled"] as? Bool ?? false],
         "stickyScroll": ["enabled": settings["editor:stickyscrollenabled"] as? Bool ?? false],
         "wordWrap": settings["editor:wordwrap"] as? Bool == true ? "on" : "off"]
    }
    func configure(_ settings: [String: Any]) {
        guard mounted else {
            pendingSettings = settings
            return
        }
        callAsyncJavaScript("editor.updateOptions(options)", arguments: ["options": Self.options(settings)],
                            in: nil, in: .page, completionHandler: nil)
    }
    func setReadOnly(_ frozen: Bool) {
        guard mounted else { return }
        callAsyncJavaScript("editor.updateOptions({ readOnly: frozen })", arguments: ["frozen": frozen],
                            in: nil, in: .page, completionHandler: nil)
    }

    func focusEditor() {
        window?.makeFirstResponder(self)
        guard mounted else { return }
        evaluateJavaScript("editor.focus()", completionHandler: nil)
    }
    func action(_ name: String) {
        focusEditor()
        guard mounted else { return }
        callAsyncJavaScript("editor.trigger('menu', name, null)", arguments: ["name": name], in: nil, in: .page, completionHandler: nil)
    }
    override func performTextFinderAction(_ sender: Any?) {
        action((sender as? NSMenuItem)?.tag == Int(NSTextFinder.Action.showReplaceInterface.rawValue) ? "editor.action.startFindReplaceAction" : "actions.find")
    }
}
