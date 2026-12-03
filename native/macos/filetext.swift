// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

enum FileText {
    // NSString offsets match TextKit selections, including surrogate pairs and CRLF.
    static func lineStart(_ number: Int, in text: NSString) -> Int? {
        guard number > 0 else { return nil }
        var start = 0
        var end = 0
        var contentEnd = 0
        for _ in 1..<number {
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
            guard contentEnd < end, end > start else { return nil }
            start = end
        }
        return start
    }

    static func positionSuffix(in path: String) -> Range<String.Index>? {
        path.range(of: #":[0-9]+(?::[0-9]+)?$"#, options: .regularExpression)
    }

    static func sourceOffset(_ position: String, in text: NSString) -> Int? {
        let parts = position.split(separator: ":", maxSplits: 1)
        guard let first = parts.first, let line = Int(first),
              let start = lineStart(line, in: text) else { return nil }
        guard parts.count == 2, let column = Int(parts[1]), column > 1 else { return start }
        var end = start
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        let content = text.substring(with: NSRange(location: start, length: end - start))
        return start + content.prefix(column - 1).utf16.count
    }

    static let markdownLimit = 512 * 1024

    // Foundation parses block structure into presentation intents. TextKit needs
    // explicit paragraph separators and display attributes to show that structure.
    static func markdown(_ source: String, size: CGFloat) throws -> NSAttributedString {
        let parsed = try AttributedString(markdown: source)
        let result = NSMutableAttributedString()
        var previousBlock: Int?
        var previousRow: Int?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity
            let inline = run.inlinePresentationIntent ?? []
            var bold = inline.contains(.stronglyEmphasized)
            var code = inline.contains(.code)
            var pointSize = size
            var marker = ""
            var depth = 0
            var row: Int?
            var heading: Int?
            var diagram = false
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 7
            style.lineSpacing = 2
            for element in components {
                switch element.kind {
                case .header(let level):
                    heading = level
                    bold = true
                    pointSize = size * [1.8, 1.5, 1.3, 1.2, 1.1, 1][max(0, min(5, level - 1))]
                    style.paragraphSpacingBefore = 10
                case .codeBlock(let language):
                    diagram = language?.lowercased() == "mermaid"
                    code = true
                    style.paragraphSpacing = 0
                case .listItem(let ordinal):
                    if depth == 0 { marker = "\(ordinal).  " }
                    depth += 1
                    style.paragraphSpacing = 3
                case .unorderedList:
                    if depth == 1 { marker = "•  " }
                case .blockQuote:
                    marker = "│  " + marker
                    depth += 1
                case .tableHeaderRow:
                    bold = true
                    row = element.identity
                case .tableRow:
                    row = element.identity
                case .thematicBreak:
                    marker = "────────"
                default: break
                }
            }
            style.firstLineHeadIndent = CGFloat(max(0, depth - 1)) * size * 1.6
            style.headIndent = CGFloat(depth) * size * 1.6
            let weight: NSFont.Weight = bold ? .semibold : .regular
            var font = code ? NSFont.monospacedSystemFont(ofSize: pointSize, weight: weight) : .systemFont(ofSize: pointSize, weight: weight)
            if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: style,
            ]
            if block != previousBlock {
                if result.length > 0 {
                    let separator = row != nil && row == previousRow ? "   │   " : "\n"
                    result.append(NSAttributedString(string: separator, attributes: attributes))
                }
                if !marker.isEmpty { result.append(NSAttributedString(string: marker, attributes: attributes)) }
                previousBlock = block
                previousRow = row
            }
            if code { attributes[.backgroundColor] = NSColor.quaternaryLabelColor }
            if let heading { attributes[.markdownHeading] = heading }
            if diagram { attributes[.markdownDiagram] = true }
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, link.absoluteString.hasPrefix("#") ||
                ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                attributes[.link] = link
            }
            var text = inline.contains(.softBreak) ? " " : String(parsed[run.range].characters)
            if let image = run.imageURL {
                attributes[.markdownImage] = image
                if text == "\u{fffc}" { text = "[Image]" }
            }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }
}
