// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import ImageIO
import WebKit

extension NSAttributedString.Key {
    static let markdownHeading = NSAttributedString.Key("heading")
    static let markdownImage = NSAttributedString.Key("markdownImage")
    static let markdownDiagram = NSAttributedString.Key("mermaid")
}

@MainActor
final class MarkdownPreview: NSView, NSTextViewDelegate {
    private let text: NSTextView
    private(set) var entries = [WorkspaceChoice]()
    private var headings: [Int] = []
    private var anchors: [String: Int] = [:]
    private(set) var rendering: Task<Void, Never>?

    init(scroll: NSScrollView, text: NSTextView, directory: FileLocation, client: WaveClient) {
        self.text = text
        super.init(frame: .zero)
        text.delegate = self
        addSubview(scroll)
        let document = text.attributedString()
        let full = NSRange(location: 0, length: document.length)
        let string = document.string as NSString
        var duplicates: [String: Int] = [:]
        document.enumerateAttribute(.markdownHeading, in: full) { value, range, stop in
            guard let level = value as? Int else { return }
            let title = string.substring(with: range)
            let base = title.lowercased().filter { $0.isLetter || $0.isNumber || " -_".contains($0) }
                .replacingOccurrences(of: " ", with: "-")
            var slug = base
            while anchors[slug] != nil {
                duplicates[base, default: 0] += 1
                slug = base + "-" + String(duplicates[base]!)
            }
            anchors[slug] = headings.count
            entries.append(WorkspaceChoice(group: "Headings", title: String(title.prefix(180)),
                                           symbol: "number", command: "jump", value: String(headings.count),
                                           shortcut: "H\(level)"))
            headings.append(range.location)
            if headings.count == 1000 { stop.pointee = true }
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if headings.count > 1 {
            let contents = NSButton(title: "Contents", target: self, action: #selector(selectHeading))
            contents.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)
            contents.imagePosition = .imageLeading
            contents.bezelStyle = .texturedRounded
            contents.showsBorderOnlyWhileMouseInside = true
            contents.contentTintColor = Chrome.secondary
            contents.controlSize = .small
            contents.font = .systemFont(ofSize: 11.5, weight: .medium)
            contents.translatesAutoresizingMaskIntoConstraints = false
            let divider = ChromeDivider()
            divider.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contents)
            addSubview(divider)
            NSLayoutConstraint.activate([
                contents.topAnchor.constraint(equalTo: topAnchor, constant: 5),
                contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                contents.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
                divider.topAnchor.constraint(equalTo: contents.bottomAnchor, constant: 5),
                divider.leadingAnchor.constraint(equalTo: leadingAnchor),
                divider.trailingAnchor.constraint(equalTo: trailingAnchor),
                divider.heightAnchor.constraint(equalToConstant: 1),
                scroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            ])
        } else {
            scroll.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        var media: [(range: NSRange, source: Media)] = []
        document.enumerateAttributes(in: full) { attributes, range, stop in
            if let image = attributes[.markdownImage] as? URL, let parts = MarkdownImage.path(image) {
                media.append((range, .image(parts)))
            } else if attributes[.markdownDiagram] != nil {
                media.append((range, .diagram(string.substring(with: range))))
            }
            if media.count == 64 { stop.pointee = true }
        }
        if !media.isEmpty { render(media, directory: directory, client: client) }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { rendering?.cancel() }
    func close() { rendering?.cancel() }

    @objc private func selectHeading() {
        ToolPanels.shared.show("Contents", size: NSSize(width: 520, height: 440), in: self) { close in
            WorkspaceBrowser(entries: self.entries, placeholder: "Find a heading", close: close) { [weak self] _, value in
                if let index = Int(value) { self?.jump(index) }
            }
        }
    }

    func jump(_ index: Int) {
        guard headings.indices.contains(index) else { return }
        let range = NSRange(location: headings[index], length: 0)
        text.setSelectedRange(range)
        if let layout = text.layoutManager, let container = text.textContainer {
            layout.ensureLayout(for: container)
            let glyph = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyph, in: container)
            let top = max(0, rect.minY + text.textContainerOrigin.y - 8)
            text.scroll(NSPoint(x: 0, y: top))
        } else {
            text.scrollRangeToVisible(range)
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return true }
        if url.absoluteString.hasPrefix("#"), let fragment = String(url.absoluteString.dropFirst()).removingPercentEncoding,
           let index = anchors[fragment.lowercased()] {
            jump(index)
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            NSWorkspace.shared.open(url)
        } else if url.scheme == "mailto", url.query == nil {
            NSWorkspace.shared.open(url)
        }
        return true
    }

    private enum Media {
        case image([String])
        case diagram(String)
    }

    private func render(_ media: [(range: NSRange, source: Media)], directory: FileLocation, client: WaveClient) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        rendering = Task { [weak self] in
            var diagrams: MermaidRenderer?
            var remote = RemoteMarkdownImages(client: client)
            var shift = 0
            var pixels = 8_000_000
            for item in media {
                guard !Task.isCancelled, pixels > 0 else { break }
                let bitmap: CGImage?
                let scale: CGFloat
                switch item.source {
                case .image(let parts):
                    if directory.local {
                        bitmap = await MarkdownImage.read(parts, in: directory.url)
                    } else {
                        bitmap = try? await remote.read(parts, in: directory)
                    }
                    scale = 1
                case .diagram(let source):
                    if diagrams == nil { diagrams = try? MermaidRenderer(dark: dark) }
                    bitmap = await diagrams?.render(source)
                    scale = 2
                }
                guard let bitmap, !Task.isCancelled, let self, let storage = text.textStorage else { continue }
                pixels -= bitmap.width * bitmap.height
                guard pixels >= 0 else { break }
                let range = NSRange(location: item.range.location + shift, length: item.range.length)
                let size = NSSize(width: CGFloat(bitmap.width) / scale, height: CGFloat(bitmap.height) / scale)
                let image = MarkdownAttachment()
                image.image = NSImage(cgImage: bitmap, size: size)
                let replacement = NSMutableAttributedString(attachment: image)
                var attributes = storage.attributes(at: range.location, effectiveRange: nil)
                attributes[.backgroundColor] = nil
                attributes[.markdownImage] = nil
                attributes[.markdownDiagram] = nil
                replacement.addAttributes(attributes, range: NSRange(location: 0, length: 1))
                storage.replaceCharacters(in: range, with: replacement)
                shift += 1 - range.length
                for index in headings.indices where headings[index] >= NSMaxRange(range) {
                    headings[index] += 1 - range.length
                }
            }
        }
    }
}

private final class MarkdownAttachment: NSTextAttachment {
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: NSRect,
                                   glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        guard let size = image?.size else { return .zero }
        let scale = min(1, max(1, lineFrag.width - 16) / size.width)
        return NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
    }
}

enum MarkdownImage {
    static let byteLimit = 8 << 20

    static func path(_ url: URL) -> [String]? {
        let bytes = url.path.utf8
        guard url.scheme == nil, url.host == nil, bytes.count <= 4096,
              bytes.first != UInt8(ascii: "/"), !bytes.contains(0), !bytes.contains(UInt8(ascii: "\\")),
              ["png", "jpg", "jpeg", "gif", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        let parts = bytes.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }.filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts
    }

    fileprivate static func read(_ parts: [String], in root: URL) async -> CGImage? {
        guard root.isFileURL, root.path != "/" else { return nil }
        // Resolve every component against the same directory descriptor without following symlinks.
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        let fd = openat(directory, parts.joined(separator: "/"), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= byteLimit,
              let data = try? file.read(upToCount: Int(info.st_size)) else { return nil }
        return await bitmap(data)
    }

    static func bitmap(_ data: Data) async -> CGImage? {
        guard data.starts(with: [0x89, 0x50, 0x4e, 0x47]) || data.starts(with: [0xff, 0xd8, 0xff]) ||
              data.starts(with: "GIF8".utf8) || (data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WEBP".utf8)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32_000_000 / height else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ] as CFDictionary)
    }
}

@MainActor
private struct RemoteMarkdownImages {
    let client: WaveClient
    private var remainingBytes = 32 << 20
    private var remainingEntries = 16_384
    private var remainingLists = 128

    init(client: WaveClient) { self.client = client }

    // fileinfo follows symlinks. Directory listings preserve each component's
    // own mode; check them before reading and compare metadata on every chunk.
    private mutating func entry(_ name: String, in folder: FileLocation) async throws -> FileEntry? {
        guard remainingLists > 0, remainingEntries > 0 else { return nil }
        try Task.checkCancellation()
        remainingLists -= 1
        let args: [String: Any] = ["path": folder.uri, "opts": ["limit": remainingEntries]]
        for try await page in client.stream("fileliststream", args, timeoutMS: 10_000) {
            try Task.checkCancellation()
            guard let entries = (page as? [String: Any])?["fileinfo"] as? [[String: Any]] else { return nil }
            remainingEntries -= entries.count
            guard remainingEntries >= 0 else { return nil }
            for info in entries {
                guard let file = info["name"] as? String, file.utf8.elementsEqual(name.utf8) else { continue }
                let entry = try FileEntry(folder.child(name), info: info)
                guard !entry.link, let mode = info["modestr"] as? String,
                      mode.first == (entry.directory ? "d" : "-") else { return nil }
                return entry
            }
        }
        return nil
    }

    mutating func read(_ parts: [String], in root: FileLocation) async throws -> CGImage? {
        guard remainingBytes > 0, root.path != "/", !root.connection.contains("/"), parts.count <= 12,
              !parts.contains(where: { $0.contains(":") }), let name = parts.last else { return nil }
        var folder = root
        for part in parts.dropLast() {
            guard let next = try await entry(part, in: folder), next.directory else { return nil }
            folder = next.location
        }
        guard let file = try await entry(name, in: folder), !file.directory, file.size > 0,
              file.size <= min(MarkdownImage.byteLimit, remainingBytes) else { return nil }
        remainingBytes -= Int(file.size)
        var data = Data(capacity: Int(file.size))
        while data.count < file.size {
            let count = min(1 << 20, Int(file.size) - data.count)
            let args: [String: Any] = ["info": ["path": file.location.uri], "at": ["offset": data.count, "size": count]]
            guard let result = try await client.rpc("fileread", args, timeoutMS: 15_000) as? [String: Any],
                  let info = result["info"] as? [String: Any], let encoded = result["data64"] as? String,
                  encoded.utf8.count == (count + 2) / 3 * 4 else { return nil }
            let current = try FileEntry(file.location, info: info)
            guard current.mode == file.mode, current.size == file.size, current.modified == file.modified,
                  let bytes = Data(base64Encoded: encoded), bytes.count == count else { return nil }
            data.append(bytes)
        }
        try Task.checkCancellation()
        return await MarkdownImage.bitmap(data)
    }
}

@MainActor
private final class MermaidRenderer: NSObject, WKNavigationDelegate {
    private let page: WKWebView
    private var loading: CheckedContinuation<Bool, Never>?
    private var ready = false
    private let dark: Bool

    init(dark: Bool) throws {
        self.dark = dark
        let override = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_APP_PATH"]
        let root = override.map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
        let script = try String(contentsOf: root.appendingPathComponent("mermaid.js"), encoding: .utf8)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                                                       forMainFrameOnly: true, in: .defaultClient))
        page = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), configuration: configuration)
        super.init()
        page.navigationDelegate = self
    }

    func render(_ source: String) async -> CGImage? {
        guard source.utf8.count <= 32_768, !source.contains("%%{"),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("---") else { return nil }
        if !ready {
            ready = await withCheckedContinuation { continuation in
                loading = continuation
                page.loadHTMLString("""
                    <!doctype html><meta http-equiv="Content-Security-Policy"
                    content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
                    <body></body>
                    """, baseURL: nil)
            }
        }
        guard ready, !Task.isCancelled else { return nil }
        // Pass diagram text as data in an isolated world; only pixels leave WebKit.
        let result = try? await page.callAsyncJavaScript("""
            mermaid.initialize({startOnLoad:false, securityLevel:"strict", maxEdges:300, htmlLabels:false,
                                suppressErrorRendering:true, theme:dark ? "dark" : "default"});
            const {svg} = await mermaid.render("diagram", source);
            const root = new DOMParser().parseFromString(svg, "image/svg+xml").documentElement;
            const {width, height} = root.viewBox.baseVal;
            if (!(width > 0 && height > 0)) return "";
            const scale = Math.min(2, 2048 / Math.max(width, height));
            const canvas = document.createElement("canvas");
            canvas.width = Math.ceil(width * scale);
            canvas.height = Math.ceil(height * scale);
            root.setAttribute("width", canvas.width);
            root.setAttribute("height", canvas.height);
            root.removeAttribute("style");
            const image = new Image();
            image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(new XMLSerializer().serializeToString(root));
            await image.decode();
            const ctx = canvas.getContext("2d");
            ctx.fillStyle = dark ? "#1e1e1e" : "white";
            ctx.fillRect(0, 0, canvas.width, canvas.height);
            ctx.drawImage(image, 0, 0);
            return canvas.toDataURL("image/png").split(",")[1];
            """, arguments: ["source": source, "dark": dark], in: nil, contentWorld: .defaultClient)
        guard let encoded = result as? String, let data = Data(base64Encoded: encoded) else { return nil }
        return await MarkdownImage.bitmap(data)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(loading != nil && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    private func finish(_ success: Bool) {
        loading?.resume(returning: success)
        loading = nil
        ready = success
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
}
