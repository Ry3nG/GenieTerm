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
    private let contents = NSPopUpButton(frame: .zero, pullsDown: true)
    private var headings: [Int] = []
    private var anchors: [String: Int] = [:]
    private var rendering: Task<Void, Never>?

    init(scroll: NSScrollView, text: NSTextView, directory: URL?) {
        self.text = text
        super.init(frame: .zero)
        text.delegate = self
        addSubview(scroll)
        let document = text.attributedString()
        let full = NSRange(location: 0, length: document.length)
        let string = document.string as NSString
        contents.addItem(withTitle: "Table of Contents")
        contents.target = self
        contents.action = #selector(selectHeading)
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
            let item = NSMenuItem(title: String(title.prefix(120)), action: nil, keyEquivalent: "")
            item.indentationLevel = max(0, level - 1)
            item.tag = headings.count
            contents.menu?.addItem(item)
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
            addSubview(contents)
            contents.controlSize = .small
            contents.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                contents.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                contents.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                scroll.topAnchor.constraint(equalTo: contents.bottomAnchor, constant: 4),
            ])
        } else {
            scroll.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        var media: [(range: NSRange, source: Media)] = []
        document.enumerateAttributes(in: full) { attributes, range, stop in
            if let image = attributes[.markdownImage] as? URL, let directory {
                media.append((range, .image(directory, image)))
            } else if attributes[.markdownDiagram] != nil {
                media.append((range, .diagram(string.substring(with: range))))
            }
            if media.count == 64 { stop.pointee = true }
        }
        if !media.isEmpty { render(media) }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { rendering?.cancel() }

    @objc private func selectHeading() {
        if let index = contents.selectedItem?.tag { jump(index) }
    }

    private func jump(_ index: Int) {
        let range = NSRange(location: headings[index], length: 0)
        text.setSelectedRange(range)
        text.scrollRangeToVisible(range)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return true }
        if url.absoluteString.hasPrefix("#"), let fragment = String(url.absoluteString.dropFirst()).removingPercentEncoding,
           let index = anchors[fragment] {
            jump(index)
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            NSWorkspace.shared.open(url)
        } else if url.scheme == "mailto", url.query == nil {
            NSWorkspace.shared.open(url)
        }
        return true
    }

    private enum Media {
        case image(URL, URL)
        case diagram(String)
    }

    private func render(_ media: [(range: NSRange, source: Media)]) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        rendering = Task { [weak self] in
            var diagrams: MermaidRenderer?
            var shift = 0
            var pixels = 8_000_000
            for item in media {
                guard !Task.isCancelled, pixels > 0 else { break }
                let bitmap: CGImage?
                let scale: CGFloat
                switch item.source {
                case .image(let directory, let url):
                    bitmap = await MarkdownImage.read(url, in: directory)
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
    static func read(_ url: URL, in root: URL) async -> CGImage? {
        let path = url.path
        guard root.isFileURL, root.path != "/", url.scheme == nil, url.host == nil,
              !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\"),
              !path.split(separator: "/").contains(".."),
              ["png", "jpg", "jpeg", "gif", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        // Resolve every component against the same directory descriptor without following symlinks.
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        let fd = openat(directory, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 8 << 20,
              let data = try? file.read(upToCount: Int(info.st_size)) else { return nil }
        return bitmap(data)
    }

    static func bitmap(_ data: Data) -> CGImage? {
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
        return MarkdownImage.bitmap(data)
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
