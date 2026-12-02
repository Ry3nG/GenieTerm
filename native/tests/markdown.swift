// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@MainActor
func testMarkdown() async throws {
    let fm = FileManager.default
    let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = fixture.appendingPathComponent("document")
    let assets = directory.appendingPathComponent("assets")
    try fm.createDirectory(at: assets, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: fixture) }
    let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBBkAAAAASUVORK5CYII=")!
    try pixel.write(to: assets.appendingPathComponent("a b.png"))
    let outside = fixture.appendingPathComponent("outside.png")
    try pixel.write(to: outside)
    try fm.createSymbolicLink(at: assets.appendingPathComponent("alias.png"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: directory.appendingPathComponent("up"), withDestinationURL: fixture)
    for blocked in ["%2e%2e/outside.png", "up/outside.png", "assets/alias.png", outside.absoluteString,
                    "//example.invalid/pixel.png", "https://example.invalid/pixel.png"] {
        guard await MarkdownImage.read(URL(string: blocked)!, in: directory) == nil else {
            throw FileProblem("Unsafe Markdown image loaded.")
        }
    }
    let formatted = try FileText.markdown("""
        # **Native** preview

        ![local](assets/a%20b.png)

        ```mermaid
        graph TD
        A[First] --> B[Next]
        ```

        ## 第二节

        <script>literal</script>

        [File](\(outside.absoluteString))

        [Top](#native-preview)
        """, size: 13)
    let scroll = NSTextView.scrollableTextView()
    let text = scroll.documentView as! NSTextView
    text.isRichText = true
    text.isEditable = false
    text.textStorage!.setAttributedString(formatted)
    let preview = MarkdownPreview(scroll: scroll, text: text, directory: directory)
    preview.frame.size = NSSize(width: 400, height: 300)
    preview.layoutSubtreeIfNeeded()
    for _ in 0..<400 {
        if text.string.components(separatedBy: "\u{fffc}").count == 3 { break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard text.string.components(separatedBy: "\u{fffc}").count == 3,
          text.string.contains("literal"),
          text.textStorage?.attribute(.link, at: (text.string as NSString).range(of: "File").location, effectiveRange: nil) == nil,
          let menu = preview.subviews.compactMap({ $0 as? NSPopUpButton }).first,
          menu.itemTitles == ["Table of Contents", "Native preview", "第二节"] else {
        throw FileProblem("Missing Markdown diagrams, local images, or headings.")
    }
    menu.selectItem(at: 2)
    menu.sendAction(menu.action, to: menu.target)
    guard text.selectedRange().location == (text.string as NSString).range(of: "第二节").location else {
        throw FileProblem("Table of contents did not jump past an image.")
    }
    let index = (text.string as NSString).range(of: "Top").location
    guard index != NSNotFound, let link = text.textStorage?.attribute(.link, at: index, effectiveRange: nil),
          preview.textView(text, clickedOnLink: link, at: index), text.selectedRange().location == 0 else {
        throw FileProblem("Markdown heading link did not scroll to its target.")
    }
    print("Markdown navigation, Mermaid, relative images and directory isolation passed.")
}
