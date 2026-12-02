// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import WebKit

@MainActor
func makeFileView(client: WaveClient, block: [String: Any], open: @escaping ([String: Any]) -> Void) -> NSView {
    let settings = WorkspaceManager.settings
    let meta = block["meta"] as? [String: Any] ?? [:]
    if ["web", "webview"].contains(meta["view"] as? String ?? "") {
        return NativeWebView(client: client, block: block, settings: settings, open: open)
    }
    return NativeFilesView(client: client, block: block, settings: settings, open: open)
}

@MainActor
class NativeToolView: NSView, NativeBlockLifecycle {
    let client: WaveClient
    let blockID: String?
    var settings: [String: Any]
    let openBlock: ([String: Any]) -> Void
    var meta: [String: Any]
    let toolbar = NSStackView()
    let address = NSTextField()
    let content = NSView()
    let footer = NSStackView()
    private let stack = NSStackView()
    private var notice: NSView?
    let status = NSTextField(labelWithString: "")
    private(set) var disposed = false
    private var pendingUpdate: Task<Void, Never>?

    init(client: WaveClient, block: [String: Any], settings: [String: Any], open: @escaping ([String: Any]) -> Void) {
        self.client = client
        self.blockID = block["oid"] as? String
        self.settings = settings
        self.meta = block["meta"] as? [String: Any] ?? [:]
        self.openBlock = open
        super.init(frame: .zero)
        for row in [toolbar, content, footer] { stack.addArrangedSubview(row) }
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for row in [toolbar, footer] {
            row.spacing = row === toolbar ? 2 : 6
            row.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
            row.distribution = .fill
            row.setHuggingPriority(.required, for: .vertical)
        }
        address.bezelStyle = .roundedBezel
        address.lineBreakMode = .byTruncatingMiddle
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.target = self
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(status)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func addButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button.image = image
            button.imagePosition = .imageOnly
        }
        button.bezelStyle = .texturedRounded
        button.showsBorderOnlyWhileMouseInside = true
        button.contentTintColor = Chrome.secondary
        button.widthAnchor.constraint(equalToConstant: 25).isActive = true
        button.toolTip = title
        button.setAccessibilityLabel(title)
        toolbar.addArrangedSubview(button)
        return button
    }

    func show(_ view: NSView) {
        content.subviews.forEach { $0.removeFromSuperview() }
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
    }

    func showNotice(_ view: NSView?) {
        if let notice {
            stack.removeArrangedSubview(notice)
            notice.removeFromSuperview()
        }
        notice = view
        if let view {
            view.setContentHuggingPriority(.required, for: .vertical)
            stack.insertArrangedSubview(view, at: stack.arrangedSubviews.count - 1)
        }
    }

    func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? .systemRed : .secondaryLabelColor
    }

    func record(_ changes: [String: Any]) {
        meta.merge(changes) { _, new in new }
        guard let blockID, !disposed else { return }
        let previous = pendingUpdate
        pendingUpdate = Task { [weak self] in
            await previous?.value
            guard let self, !self.disposed else { return }
            do {
                _ = try await self.client.rpc("setmeta", ["oref": "block:" + blockID, "meta": changes])
            } catch {
                self.message("Could not save navigation. " + error.localizedDescription, error: true)
            }
        }
    }

    func focus() { window?.makeFirstResponder(address) }
    func canClose() -> Bool { true }
    func dispose() {
        disposed = true
        pendingUpdate?.cancel()
    }
    func updateBlock(_ block: [String: Any]) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command],
           event.charactersIgnoringModifiers == "l", hasFocus {
            window?.makeFirstResponder(address)
            address.selectText(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    var hasFocus: Bool {
        let responder = window?.firstResponder as? NSView
        return responder === self || responder?.isDescendant(of: self) == true
    }
}

@MainActor
final class NativeWebView: NativeToolView, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let web = WKWebView(frame: .zero)
    private var backButton: NSButton!
    private var nextButton: NSButton!
    private var reloadButton: NSButton!
    private var failedURL: URL?
    private var locationObservation: NSKeyValueObservation?
    private var downloads = Set<WKDownload>()

    private var home: String {
        meta["pinnedurl"] as? String ?? settings["web:defaulturl"] as? String ?? "https://github.com/Ry3nG/GenieTerm"
    }

    override init(client: WaveClient, block: [String: Any], settings: [String: Any], open: @escaping ([String: Any]) -> Void) {
        super.init(client: client, block: block, settings: settings, open: open)
        backButton = addButton("chevron.left", "Back", #selector(back))
        nextButton = addButton("chevron.right", "Forward", #selector(forward))
        reloadButton = addButton("arrow.clockwise", "Reload or stop", #selector(reload))
        addButton("house", "Home", #selector(goHome))
        address.placeholderString = "Search or enter address"
        address.action = #selector(go)
        toolbar.addArrangedSubview(address)
        addButton("arrow.up.forward.app", "Open in browser", #selector(external))
        let retry = NSButton(title: "Retry", target: self, action: #selector(reload))
        retry.controlSize = .small
        retry.setAccessibilityLabel("Retry loading this page")
        footer.addArrangedSubview(retry)
        toolbar.isHidden = meta["web:hidenav"] as? Bool == true
        footer.isHidden = true
        show(web)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        locationObservation = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateLocation() }
        }
        load(meta["url"] as? String ?? home)
        updateButtons()
    }

    required init?(coder: NSCoder) { nil }

    static func destination(_ input: String, search: String?) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) {
            return url
        }
        if !text.contains(where: { $0.isWhitespace }), let url = URL(string: "http://" + text), let host = url.host {
            if host == "localhost" || host.hasPrefix("[") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return url }
            if host.contains(".") { return URL(string: "https://" + text) }
        }
        let query = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
        let template = search ?? "https://www.google.com/search?q={query}"
        guard let url = URL(string: template.replacingOccurrences(of: "{query}", with: query)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func load(_ text: String) {
        guard let url = Self.destination(text, search: settings["web:defaultsearch"] as? String) else {
            address.stringValue = text
            return
        }
        address.stringValue = url.absoluteString
        if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url) }
        else { web.load(URLRequest(url: url)) }
    }

    private func updateButtons() {
        backButton.isEnabled = web.canGoBack
        nextButton.isEnabled = web.canGoForward
        let buttonTitle = web.isLoading ? "Stop loading" : "Reload page"
        reloadButton.image = NSImage(systemSymbolName: web.isLoading ? "xmark" : "arrow.clockwise", accessibilityDescription: buttonTitle)
        reloadButton.toolTip = buttonTitle
        reloadButton.setAccessibilityLabel(buttonTitle)
    }

    private func updateLocation() {
        guard !disposed, let url = web.url, ["file", "http", "https"].contains(url.scheme ?? "") else { return }
        if address.currentEditor() == nil { address.stringValue = url.absoluteString }
        updateButtons()
        if meta["url"] as? String != url.absoluteString { record(["url": url.absoluteString]) }
    }

    @objc private func back() { web.goBack() }
    @objc private func forward() { web.goForward() }
    @objc private func goHome() { load(home) }
    @objc private func go() { load(address.stringValue); window?.makeFirstResponder(web) }
    @objc private func reload() {
        if web.isLoading { web.stopLoading() }
        else if let failedURL { load(failedURL.absoluteString) }
        else if web.url == nil { load(address.stringValue) }
        else { web.reload() }
    }
    @objc private func external() {
        if let url = web.url { NSWorkspace.shared.open(url) }
    }

    func selector(_ data: [String: Any]) async throws -> [String] {
        guard let selector = data["selector"] as? String, !selector.isEmpty else {
            throw FileProblem("Provide a CSS selector.")
        }
        let opts = data["opts"] as? [String: Any] ?? [:]
        let result = try await web.callAsyncJavaScript("""
            const nodes = all ? [...document.querySelectorAll(query)] : [document.querySelector(query)];
            return nodes.filter(Boolean).map(node => inner ? node.innerHTML : node.outerHTML);
            """, arguments: ["query": selector, "all": opts["all"] as? Bool == true, "inner": opts["inner"] as? Bool == true],
            in: nil, contentWorld: .defaultClient)
        return result as? [String] ?? []
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failedURL = nil
        footer.isHidden = true
        updateButtons()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateLocation() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !disposed else { return }
        failedURL = nil
        updateButtons()
        footer.isHidden = false
        message("The web page stopped responding. Retry to reload it.", error: true)
    }
    private func failed(_ error: Error) {
        updateButtons()
        guard !disposed, (error as NSError).code != NSURLErrorCancelled else { return }
        if let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           ["https", "http", "file"].contains(url.scheme?.lowercased() ?? "") { failedURL = url }
        footer.isHidden = false
        message(error.localizedDescription, error: true)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme ?? "") {
            openBlock(["view": "web", "url": url.absoluteString])
        }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.shouldPerformDownload ? .download : .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads.insert(download)
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads.insert(download)
        download.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (suggestedFilename as NSString).lastPathComponent
        guard panel.runModal() == .OK else { downloads.remove(download); return nil }
        return panel.url
    }
    func downloadDidFinish(_ download: WKDownload) { downloads.remove(download) }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads.remove(download)
        failed(error)
    }
    override func focus() { window?.makeFirstResponder(web.url == nil ? address as NSView : web) }
    override func canClose() -> Bool {
        guard !downloads.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Closing this page will cancel active downloads."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Close")
        return alert.runModal() == .alertSecondButtonReturn
    }
    override func dispose() {
        super.dispose()
        locationObservation = nil
        web.stopLoading()
        web.uiDelegate = nil
        web.navigationDelegate = nil
        for download in downloads { download.cancel { _ in } }
        downloads.removeAll()
    }
    override func updateBlock(_ block: [String: Any]) {
        settings = WorkspaceManager.settings
        let old = meta["url"] as? String
        meta = block["meta"] as? [String: Any] ?? [:]
        toolbar.isHidden = meta["web:hidenav"] as? Bool == true
        if let url = meta["url"] as? String, url != old, url != web.url?.absoluteString { load(url) }
    }
}
