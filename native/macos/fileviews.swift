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
final class ChromeDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Chrome.subtleLine.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

@MainActor
class NativeToolView: NSView, NativeBlockLifecycle {
    let client: WaveClient
    private(set) var blockID: String?
    var settings: [String: Any]
    let openBlock: ([String: Any]) -> Void
    var meta: [String: Any]
    let toolbar = NSStackView()
    let address = NSTextField()
    let content = NSView()
    let footer = NSStackView()
    private let toolbarDivider = ChromeDivider()
    private let footerDivider = ChromeDivider()
    private var notice: NSView?
    let status = NSTextField(labelWithString: "")
    private(set) var disposed = false
    private var pendingUpdate: Task<Void, Never>?
    private var recordSerial = 0
    private var pendingRecords: [(serial: Int, changes: [String: Any])] = []

    init(client: WaveClient, block: [String: Any], settings: [String: Any], open: @escaping ([String: Any]) -> Void) {
        self.client = client
        self.blockID = block["oid"] as? String
        self.settings = settings
        self.meta = block["meta"] as? [String: Any] ?? [:]
        self.openBlock = open
        super.init(frame: .zero)
        for view in [toolbar, toolbarDivider, content, footerDivider, footer] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        for row in [toolbar, footer] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = row === toolbar ? 2 : 6
            row.edgeInsets = NSEdgeInsets(top: 4, left: row === toolbar ? 7 : 10, bottom: 4, right: row === toolbar ? 7 : 10)
            row.distribution = .fill
        }
        address.bezelStyle = .roundedBezel
        address.lineBreakMode = .byTruncatingMiddle
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.target = self
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(status)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        var bottomY: CGFloat = 0
        if !footer.isHidden {
            let footerHeight: CGFloat = 26
            footer.frame = NSRect(x: 0, y: 0, width: width, height: footerHeight)
            footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: 1)
            bottomY = footerHeight + 1
        }
        if let notice {
            let noticeHeight = max(28, notice.fittingSize.height)
            notice.frame = NSRect(x: 0, y: bottomY, width: width, height: noticeHeight)
            bottomY += noticeHeight
        }
        var topY = height
        if !toolbar.isHidden {
            let toolbarHeight: CGFloat = 34
            toolbar.frame = NSRect(x: 0, y: max(bottomY, height - toolbarHeight), width: width, height: min(toolbarHeight, max(0, height - bottomY)))
            toolbarDivider.frame = NSRect(x: 0, y: max(bottomY, toolbar.frame.minY - 1), width: width, height: toolbar.frame.minY > bottomY ? 1 : 0)
            topY = toolbarDivider.frame.minY
        }
        content.frame = NSRect(x: 0, y: bottomY, width: width, height: max(0, topY - bottomY))
        for child in content.subviews {
            child.frame = content.bounds
        }
    }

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
        let width = button.widthAnchor.constraint(equalToConstant: 25)
        width.priority = .defaultHigh
        width.isActive = true
        button.toolTip = title
        button.setAccessibilityLabel(title)
        toolbar.addArrangedSubview(button)
        return button
    }

    func show(_ view: NSView) {
        content.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        needsLayout = true
    }

    func setToolbarHidden(_ hidden: Bool) {
        toolbar.isHidden = hidden
        toolbarDivider.isHidden = hidden
        needsLayout = true
    }

    func setFooterHidden(_ hidden: Bool) {
        footer.isHidden = hidden
        footerDivider.isHidden = hidden
        needsLayout = true
    }

    func showNotice(_ view: NSView?) {
        if let notice {
            notice.removeFromSuperview()
        }
        notice = view
        if let view {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        needsLayout = true
    }

    func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? .systemRed : .secondaryLabelColor
    }

    func record(_ changes: [String: Any]) {
        meta.merge(changes) { _, new in new }
        guard let blockID, !disposed else { return }
        recordSerial += 1
        let serial = recordSerial
        pendingRecords.append((serial, changes))
        if pendingRecords.count > 16 { pendingRecords.removeFirst(pendingRecords.count - 16) }
        let previous = pendingUpdate
        pendingUpdate = Task { [weak self] in
            await previous?.value
            guard let self, self.blockID == blockID, !self.disposed else { return }
            do {
                _ = try await self.client.rpc("setmeta", ["oref": "block:" + blockID, "meta": changes])
            } catch {
                guard self.blockID == blockID else { return }
                self.message("Could not save navigation. " + error.localizedDescription, error: true)
            }
            // Keep the record briefly so a broker echo arriving right after the RPC still matches.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.pendingRecords.removeAll { $0.serial == serial }
            }
        }
    }

    func isStaleRecord(_ next: [String: Any]) -> Bool {
        guard pendingRecords.count > 1 else {
            if let only = pendingRecords.first, Self.metaMatches(next, changes: only.changes) {
                pendingRecords.removeAll()
            }
            return false
        }
        if let last = pendingRecords.last, Self.metaMatches(next, changes: last.changes) {
            pendingRecords.removeAll()
            return false
        }
        if let index = pendingRecords.dropLast().firstIndex(where: { Self.metaMatches(next, changes: $0.changes) }) {
            pendingRecords.removeSubrange(0...index)
            return true
        }
        return false
    }

    private static func metaMatches(_ meta: [String: Any], changes: [String: Any]) -> Bool {
        for (key, value) in changes {
            if let text = value as? String {
                if (meta[key] as? String ?? "") != text { return false }
            } else if let flag = value as? Bool {
                if (meta[key] as? Bool ?? false) != flag { return false }
            } else {
                return false
            }
        }
        return true
    }

    func focus() { window?.makeFirstResponder(address) }
    func canClose(_ review: CloseReview) async -> Bool { true }
    func detachFromBlock() {
        blockID = nil
        pendingUpdate?.cancel()
        pendingRecords.removeAll()
    }
    func dispose() {
        disposed = true
        detachFromBlock()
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

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var home: String {
        Self.nonEmpty(meta["pinnedurl"]) ?? Self.nonEmpty(settings["web:defaulturl"]) ?? "https://github.com/Ry3nG/GenieTerm"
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
        setToolbarHidden(meta["web:hidenav"] as? Bool == true)
        setFooterHidden(true)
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
            if host == "localhost" || host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return url }
            if host.contains(".") { return URL(string: "https://" + text) }
        }
        let query = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
        let template = Self.nonEmpty(search) ?? "https://www.google.com/search?q={query}"
        guard let url = URL(string: template.replacingOccurrences(of: "{query}", with: query)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func load(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            address.stringValue = ""
            return
        }
        guard let url = Self.destination(trimmed, search: settings["web:defaultsearch"] as? String) else {
            address.stringValue = text
            setFooterHidden(false)
            message("Invalid URL or search template.", error: true)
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
        if let url = failedURL ?? web.url ?? Self.destination(address.stringValue, search: nil) {
            NSWorkspace.shared.open(url)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if hasFocus, event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "[": back(); return true
            case "]": forward(); return true
            case "r": reload(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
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
        setFooterHidden(true)
        updateButtons()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateLocation() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !disposed else { return }
        failedURL = nil
        updateButtons()
        setFooterHidden(false)
        message("The web page stopped responding. Retry to reload it.", error: true)
    }
    private func failed(_ error: Error) {
        updateButtons()
        guard !disposed, (error as NSError).code != NSURLErrorCancelled else { return }
        if let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           ["https", "http", "file"].contains(url.scheme?.lowercased() ?? "") { failedURL = url }
        setFooterHidden(false)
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
    override func canClose(_ review: CloseReview) async -> Bool {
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
        let next = block["meta"] as? [String: Any] ?? [:]
        if isStaleRecord(next) {
            setToolbarHidden(next["web:hidenav"] as? Bool == true)
            return
        }
        let old = meta["url"] as? String
        meta = next
        setToolbarHidden(meta["web:hidenav"] as? Bool == true)
        if let url = meta["url"] as? String, url != old, url != web.url?.absoluteString { load(url) }
    }
}
