// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@MainActor
func testMarkdown(client: WaveClient, connection: String = "", home: URL = FileManager.default.temporaryDirectory) async throws {
    let fm = FileManager.default
    let fixture = home.appendingPathComponent(UUID().uuidString)
    let directory = fixture.appendingPathComponent("document")
    let assets = directory.appendingPathComponent("assets")
    try fm.createDirectory(at: assets, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: fixture) }
    let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=")!
    // A private ancillary chunk before IEND exercises bounded reads with a valid PNG.
    func paddedPixel(mib: UInt8, crc: [UInt8]) -> Data {
        var image = Data(pixel.dropLast(12))
        image.append(contentsOf: [0, mib << 4, 0, 0])
        image.append(contentsOf: "gtIm".utf8)
        image.append(Data(count: Int(mib) << 20))
        image.append(contentsOf: crc)
        image.append(pixel.suffix(12))
        return image
    }
    try paddedPixel(mib: 1, crc: [0x17, 0x5f, 0x0b, 0x0f]).write(to: assets.appendingPathComponent("图 #.png"))
    try paddedPixel(mib: 8, crc: [0xf7, 0x55, 0xf6, 0x7e]).write(to: assets.appendingPathComponent("too-big.png"))
    let outside = fixture.appendingPathComponent("outside.png")
    try pixel.write(to: outside)
    try fm.createSymbolicLink(at: assets.appendingPathComponent("alias.png"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: directory.appendingPathComponent("up"), withDestinationURL: fixture)
    let blocked = ["%2e%2e/outside.png", "up/outside.png", "assets/alias.png", outside.absoluteString,
                   "//example.invalid/pixel.png", "https://example.invalid/pixel.png", "assets/too-big.png"]
    let unsafeImages = blocked.map { "![blocked](\($0))" }.joined(separator: "\n\n")
    let formatted = try FileText.markdown("""
        # **Native** preview

        \(unsafeImages)

        ![relative](./assets/%E5%9B%BE%20%23.png)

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
    let path = connection.isEmpty ? directory.path : "~/" + fixture.lastPathComponent + "/document"
    let location = FileLocation(path, connection: connection)
    let preview = MarkdownPreview(scroll: scroll, text: text, directory: location, client: client)
    preview.frame.size = NSSize(width: 400, height: 300)
    preview.layoutSubtreeIfNeeded()
    await preview.rendering?.value
    guard text.string.components(separatedBy: "\u{fffc}").count == 3,
          text.string.components(separatedBy: "blocked").count == blocked.count + 1, !text.string.contains("relative"),
          text.string.contains("literal"),
          text.textStorage?.attribute(.link, at: (text.string as NSString).range(of: "File").location, effectiveRange: nil) == nil,
          let menu = preview.subviews.compactMap({ $0 as? NSPopUpButton }).first,
          menu.itemTitles == ["Table of Contents", "Native preview", "第二节"] else {
        throw FileProblem("Incorrect \(location.local ? "local" : "SSH") Markdown preview: \(text.string)")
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
    let otherScroll = NSTextView.scrollableTextView()
    let other = otherScroll.documentView as! NSTextView
    other.textStorage!.setAttributedString(formatted)
    let closing = MarkdownPreview(scroll: otherScroll, text: other, directory: location, client: client)
    closing.close()
    await closing.rendering?.value
    guard other.string == formatted.string else { throw FileProblem("Markdown continued rendering after closing.") }
    print("\(location.local ? "Local" : "SSH") Markdown navigation, Mermaid, relative images and directory isolation passed.")
}
