// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

struct PageMatch {
    let offset: Int64
    let page: Int64
    let text: String
    let selection: NSRange
}

extension NativeFileStore {
    // Search candidate start offsets in two runs, wrapping once. Each read
    // includes the final candidate's tail, even across a chunk or page boundary.
    func find(_ query: String, in entry: FileEntry, from anchor: Int64, backwards: Bool,
              progress: (Int) -> Void) async throws -> PageMatch? {
        let needle = Data(query.utf8)
        guard !needle.isEmpty, needle.count <= Self.pageSize else { throw FileProblem("Enter up to 64 KiB of search text.") }
        let count = max(0, entry.size - Int64(needle.count) + 1)
        let pivot = max(0, min(anchor, count))
        let spans = backwards ? [0..<pivot, pivot..<count] : [pivot..<count, 0..<pivot]
        var visited: Int64 = 0
        var percent = -1
        for span in spans {
            var low = span.lowerBound
            var high = span.upperBound
            while low < high {
                try Task.checkCancellation()
                let value = Int(100 * Double(visited) / Double(count))
                if value != percent { percent = value; progress(percent) }
                // Try a small range first for nearby matches. Batch subsequent
                // pages together to avoid a round trip per page on SSH.
                let size = min(high - low, visited == 0 ? Self.pageSize : 1 << 20)
                let start = backwards ? high - size : low
                let length = Int(size) + needle.count - 1
                let bytes = try await readRange(entry.location, offset: start, size: length)
                try Task.checkCancellation()
                guard bytes.count == length else { throw FileConflict() }
                if let index = await Self.locate(needle, in: bytes, backwards: backwards) {
                    try Task.checkCancellation()
                    let offset = start + Int64(index)
                    let page = offset / Self.pageSize
                    guard let result = try await textPage(entry, index: page, through: offset + Int64(needle.count)) else {
                        throw FileProblem("The matching page is not UTF-8 text.")
                    }
                    let relative = Int(offset - result.offset)
                    let data = Data(result.text.utf8)
                    guard relative >= 0, relative <= data.count - needle.count,
                          data[relative..<(relative + needle.count)] == needle,
                          try await stat(entry.location) == entry else { throw FileConflict() }
                    try Task.checkCancellation()
                    let prefix = String(decoding: data[..<relative], as: UTF8.self)
                    let range = NSRange(location: prefix.utf16.count, length: query.utf16.count)
                    return PageMatch(offset: offset, page: page, text: result.text, selection: range)
                }
                visited += size
                if backwards { high = start } else { low += size }
            }
        }
        guard try await stat(entry.location) == entry else { throw FileConflict() }
        try Task.checkCancellation()
        return nil
    }

    private nonisolated static func locate(_ needle: Data, in data: Data, backwards: Bool) async -> Int? {
        data.range(of: needle, options: backwards ? .backwards : [])?.lowerBound
    }
}

@MainActor
final class PagedTextView: NSTextView {
    var onFind: (() -> Void)?

    override func performTextFinderAction(_ sender: Any?) {
        if (sender as? NSMenuItem)?.tag == Int(NSTextFinder.Action.showFindInterface.rawValue) { onFind?() }
        else { super.performTextFinderAction(sender) }
    }
}

@MainActor
final class PageSearchBar: NSStackView, NSSearchFieldDelegate {
    let field = NSSearchField()
    let done = NSButton(title: "Done", target: nil, action: nil)
    var onFind: ((Bool) -> Void)?
    var onChange: (() -> Void)?
    var onDone: (() -> Void)?

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))
        autoresizingMask = [.width]
        distribution = .fill
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 4, left: 7, bottom: 4, right: 7)
        field.placeholderString = "Find exact text in file"
        field.toolTip = "Case-sensitive search of the entire file. Press Return to search."
        field.sendsWholeSearchString = true
        field.delegate = self
        field.target = self
        field.action = #selector(next)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(field)
        for (icon, title, action) in [("chevron.up", "Previous match", #selector(previous)), ("chevron.down", "Next match", #selector(next))] {
            let button = NSButton(title: title, target: self, action: action)
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.toolTip = title
            addArrangedSubview(button)
        }
        done.target = self
        done.action = #selector(finish)
        addArrangedSubview(done)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func previous() { onFind?(true) }
    @objc private func next() { onFind?(false) }
    @objc private func finish() { onDone?() }
    func controlTextDidChange(_ notification: Notification) { onChange?() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if commandSelector == #selector(cancelOperation(_:)) { finish(); return true }
        if commandSelector == #selector(insertNewline(_:)) {
            onFind?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        }
        return false
    }
}
