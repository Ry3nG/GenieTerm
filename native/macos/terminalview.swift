// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

struct ScreenRun: Decodable, Equatable {
    let col, width, fg, bg: Int
    let text: String
    let bold, italic, underline, strike: Bool
}

struct ScreenCursor: Decodable, Equatable {
    let row, col: Int
    let visible: Bool
}

struct CommandMark: Decodable, Equatable {
    let row: Int
    let text: String
    let exitcode: Int?
    let running: Bool
}

struct Screen: Decodable {
    let cols, rows, offset, history: Int
    let foreground, background: Int
    let lines: [[ScreenRun]]
    let cursor: ScreenCursor
    let appcursor, bracketedpaste, altscreen: Bool
    let commands: [CommandMark]
    let latest: CommandMark?
    let exit: String?
}

private final class ScreenWake {
    let signal = DispatchSource.makeUserDataAddSource(queue: .main)
    init(receive: @escaping () -> Void) {
        signal.setEventHandler(handler: receive)
        signal.activate()
    }
    deinit { signal.cancel() }
}

private func wakeTerminal(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<ScreenWake>.fromOpaque(context).takeUnretainedValue().signal.add(data: 1)
}

private struct GridPoint: Comparable {
    var col, row: Int
    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row ? lhs.col < rhs.col : lhs.row < rhs.row
    }
}

final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation {
    private var core: UnsafeMutableRawPointer?
    private var wake: ScreenWake?
    private(set) var screen: Screen?
    private var windowTitle = "GenieTerm Native"
    private(set) var tabTitle = "Terminal"
    var titleChanged: (() -> Void)?
    private let decoder = JSONDecoder()
    private let clipboard: NSPasteboard
    private let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private let left: CGFloat = 13
    private let top: CGFloat = 7
    private lazy var cellWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
    private lazy var cellHeight = ceil(font.ascender - font.descender + font.leading + 1)
    private lazy var fonts = [font, NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask),
                              NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask),
                              NSFontManager.shared.convert(font, toHaveTrait: [.boldFontMask, .italicFontMask])]
    private var colors = [Int: NSColor]()
    private var requestedCols = 0, requestedRows = 0
    private var start: GridPoint?, end: GridPoint?
    private var marked = NSAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    private var wheelRemainder: CGFloat = 0
    private var lastRead: TimeInterval = 0
    private var framePending = false
    private var deferredRead = false

    init(frame: NSRect, clipboard: NSPasteboard = .general) {
        self.clipboard = clipboard
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        clipboard = .general
        super.init(coder: coder)
    }

    func resumeDisplay() {
        window?.title = windowTitle
        if deferredRead { scheduleRead() }
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func open(helper: String) throws {
        let (cols, rows) = gridSize()
        let delivery = ScreenWake { [weak self] in self?.scheduleRead() }
        wake = delivery
        guard let handle = gt_open(helper, UInt16(cols), UInt16(rows), wakeTerminal,
                                   Unmanaged.passUnretained(delivery).toOpaque()) else {
            wake = nil
            let message = gt_last_error().map { String(cString: $0) } ?? "Unable to start the terminal."
            throw NSError(domain: "GenieTerm", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        core = handle
        requestedCols = cols
        requestedRows = rows
        readScreen()
    }

    func close() {
        guard let handle = core else { return }
        core = nil
        gt_close(handle)
        wake = nil
    }

    private func gridSize() -> (Int, Int) {
        (min(65535, max(2, Int((bounds.width - left - 5) / cellWidth))),
         min(65535, max(2, Int((bounds.height - top * 2) / cellHeight))))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let core else { return }
        let (cols, rows) = gridSize()
        guard cols != requestedCols || rows != requestedRows else { return }
        requestedCols = cols
        requestedRows = rows
        clearSelection()
        gt_resize(core, UInt16(cols), UInt16(rows))
        needsDisplay = true
    }

    private func scheduleRead() {
        guard core != nil && !framePending else { return }
        let wait = max(0, 1.0 / 120 - (ProcessInfo.processInfo.systemUptime - lastRead))
        if wait == 0 { readScreen(); return }
        framePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            self?.framePending = false
            self?.readScreen()
        }
    }

    private func readScreen() {
        guard let core else { return }
        guard let window, !window.isMiniaturized else {
            deferredRead = true
            return
        }
        deferredRead = false
        guard let json = gt_snapshot(core) else { return }
        defer { gt_free_string(json) }
        lastRead = ProcessInfo.processInfo.systemUptime
        guard let next = try? decoder.decode(Screen.self, from: Data(bytes: json, count: strlen(json))) else {
            windowTitle = "GenieTerm Native — Invalid terminal snapshot"
            window.title = windowTitle
            return
        }
        let old = screen
        screen = next
        if old?.latest?.text != next.latest?.text || old?.latest?.running != next.latest?.running ||
            old?.latest?.exitcode != next.latest?.exitcode || old?.exit != next.exit || old == nil {
            if let reason = next.exit {
                tabTitle = reason.isEmpty ? "Session ended" : reason
                windowTitle = "GenieTerm Native — " + tabTitle
            } else if let command = next.latest, !command.text.isEmpty {
                let text = command.text.components(separatedBy: .controlCharacters).joined(separator: " ")
                let status = command.running ? "running" : command.exitcode.map { "exit " + String($0) }
                tabTitle = String(text.prefix(48))
                windowTitle = "GenieTerm Native — " + String(text.prefix(100)) + (status.map { "  ·  " + $0 } ?? "")
            } else {
                tabTitle = "Terminal"
                windowTitle = "GenieTerm Native"
            }
            window.title = windowTitle
            titleChanged?()
        }
        guard let old, old.rows == next.rows, old.cols == next.cols, old.background == next.background,
              old.altscreen == next.altscreen else {
            clearSelection()
            needsDisplay = true
            return
        }
        if start != nil && old.history != next.history {
            let shift = next.history - old.history
            start?.row -= shift
            end?.row -= shift
        }
        if old.offset != next.offset || old.commands != next.commands {
            needsDisplay = true
            return
        }
        for row in next.lines.indices where row >= old.lines.count || next.lines[row] != old.lines[row] {
            setNeedsDisplay(rowRect(row))
        }
        if old.cursor != next.cursor {
            setNeedsDisplay(rowRect(old.cursor.row))
            setNeedsDisplay(rowRect(next.cursor.row))
            inputContext?.invalidateCharacterCoordinates()
        }
    }

    private func rowRect(_ row: Int) -> NSRect {
        NSRect(x: 0, y: top + CGFloat(row) * cellHeight, width: bounds.width, height: cellHeight)
    }

    func cellRect(col: Int, row: Int, width: Int = 1) -> NSRect {
        NSRect(x: left + CGFloat(col) * cellWidth, y: top + CGFloat(row) * cellHeight,
               width: CGFloat(width) * cellWidth, height: cellHeight)
    }

    private func color(_ rgb: Int) -> NSColor {
        if let known = colors[rgb] { return known }
        let value = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                            green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        if colors.count >= 1024 { colors.removeAll(keepingCapacity: true) }
        colors[rgb] = value
        return value
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = screen?.background ?? 0x17191f
        color(background).setFill()
        dirtyRect.fill()
        guard let screen else { return }
        let first = max(0, Int(floor((dirtyRect.minY - top) / cellHeight)))
        let limit = min(screen.lines.count, Int(ceil((dirtyRect.maxY - top) / cellHeight)))
        guard limit > first else { return }
        let selection = selectedPoints
        for row in first..<limit {
            let runs = screen.lines[row]
            for run in runs where run.bg != background {
                color(run.bg).setFill()
                cellRect(col: run.col, row: row, width: run.width).fill()
            }
            if let (a, b) = selection {
                let anchor = row - screen.offset
                if (a.row...b.row).contains(anchor) {
                    let lo = anchor == a.row ? a.col : 0
                    let hi = anchor == b.row ? b.col : screen.cols
                    if hi > lo {
                        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.65).setFill()
                        cellRect(col: lo, row: row, width: hi - lo).fill()
                    }
                }
            }
            for run in runs {
                let face = fonts[(run.bold ? 1 : 0) + (run.italic ? 2 : 0)]
                var attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: color(run.fg), .ligature: 0]
                if run.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                let rect = cellRect(col: run.col, row: row, width: run.width)
                (run.text as NSString).draw(at: rect.origin, withAttributes: attrs)
            }
        }
        for mark in screen.commands where (first..<limit).contains(mark.row) {
            let tint = mark.running ? 0xe5ba70 : ((mark.exitcode ?? 0) != 0 ? 0xe97980 : 0x65bb9a)
            color(tint).setFill()
            let y = rowRect(mark.row).midY
            NSBezierPath(ovalIn: NSRect(x: 3, y: y - 2, width: 4, height: 4)).fill()
        }
        let cursor = screen.cursor
        if cursor.visible && (first..<limit).contains(cursor.row) {
            let rect = cellRect(col: cursor.col, row: cursor.row)
            color(screen.foreground).setFill()
            NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2).fill()
        }
        if hasMarkedText() {
            let rect = cursorRect
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(screen.foreground),
                .backgroundColor: color(screen.background), .underlineStyle: NSUnderlineStyle.single.rawValue]
            let composing = NSMutableAttributedString(string: marked.string, attributes: attrs)
            if markedSelection.length > 0 {
                composing.addAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, range: markedSelection)
            }
            composing.draw(at: rect.origin)
            if markedSelection.length == 0 {
                let prefix = (marked.string as NSString).substring(to: markedSelection.location)
                let advance = (prefix as NSString).size(withAttributes: [.font: font]).width
                color(screen.foreground).setFill()
                NSRect(x: rect.minX + advance, y: rect.minY + 1, width: 1, height: rect.height - 2).fill()
            }
        }
    }

    private var selectedPoints: (GridPoint, GridPoint)? {
        guard let start, let end, start != end else { return nil }
        return start < end ? (start, end) : (end, start)
    }

    private func clearSelection() {
        if start != nil { needsDisplay = true }
        start = nil
        end = nil
    }

    private func pointAt(_ event: NSEvent) -> GridPoint {
        let screen = screen
        let p = convert(event.locationInWindow, from: nil)
        return GridPoint(col: min(screen?.cols ?? 0, max(0, Int(round((p.x - left) / cellWidth)))),
                         row: min((screen?.rows ?? 1) - 1, max(0, Int(floor((p.y - top) / cellHeight)))) - (screen?.offset ?? 0))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = pointAt(event)
        if !event.modifierFlags.contains(.shift) || start == nil { start = point }
        end = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        end = pointAt(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        end = pointAt(event)
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let core else { return }
        wheelRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellHeight : event.scrollingDeltaY
        let lines = Int32(clamping: Int(wheelRemainder))
        guard lines != 0 else { return }
        wheelRemainder -= CGFloat(lines)
        if screen?.altscreen == true {
            let direction = lines > 0 ? "A" : "B"
            let sequence = (screen?.appcursor == true ? "\u{1b}O" : "\u{1b}[") + direction
            send(String(repeating: sequence, count: min(abs(Int(lines)), 100)))
        } else {
            gt_scroll(core, lines)
        }
    }

    @objc func previousCommand(_ sender: Any?) { if let core { gt_jump_command(core, -1) } }
    @objc func nextCommand(_ sender: Any?) { if let core { gt_jump_command(core, 1) } }

    @objc func copy(_ sender: Any?) {
        guard let core, let screen, let (a, b) = selectedPoints,
              let text = gt_text_range(core, Int32(clamping: a.col), Int32(clamping: a.row + screen.offset),
                                       Int32(clamping: b.col), Int32(clamping: b.row + screen.offset)) else { return }
        defer { gt_free_string(text) }
        let pasteboard = clipboard
        pasteboard.clearContents()
        pasteboard.setString(String(cString: text), forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard var text = clipboard.string(forType: .string) else { return }
        text = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if screen?.bracketedpaste == true {
            text = text.replacingOccurrences(of: "\u{1b}", with: "").replacingOccurrences(of: "\u{009b}", with: "")
            text = "\u{1b}[200~" + text + "\u{1b}[201~"
        }
        send(text)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return selectedPoints != nil }
        if menuItem.action == #selector(paste(_:)) { return clipboard.canReadItem(withDataConformingToTypes: [NSPasteboard.PasteboardType.string.rawValue]) }
        return core != nil
    }

    func send(_ text: String) {
        guard let core, !text.isEmpty, screen?.exit == nil else { return }
        clearSelection()
        if (screen?.offset ?? 0) > 0 { gt_scroll(core, -Int32.max) }
        Array(text.utf8).withUnsafeBufferPointer { bytes in gt_input(core, bytes.baseAddress, bytes.count) }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { interpretKeyEvents([event]); return }
        if let bytes = TerminalKeys.sequence(for: event, appCursor: screen?.appcursor == true) {
            send(bytes)
        } else if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
        } else {
            interpretKeyEvents([event])
        }
    }

    override func doCommand(by selector: Selector) {
        switch NSStringFromSelector(selector) {
        case "insertNewline:", "insertLineBreak:": send("\r")
        case "insertTab:": send("\t")
        case "insertBacktab:": send("\u{1b}[Z")
        case "deleteBackward:": send("\u{7f}")
        case "deleteForward:": send("\u{1b}[3~")
        case "cancelOperation:": send("\u{1b}")
        default: super.doCommand(by: selector)
        }
    }

    private var cursorRect: NSRect {
        guard let cursor = screen?.cursor else { return cellRect(col: 0, row: 0) }
        return cellRect(col: cursor.col, row: cursor.row)
    }

    func hasMarkedText() -> Bool { marked.length > 0 }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [.underlineStyle, .foregroundColor, .backgroundColor] }

    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = value as? NSAttributedString ?? NSAttributedString(string: value as? String ?? "")
        var insertedAt = 0
        if replacementRange.location != NSNotFound && NSMaxRange(replacementRange) <= marked.length {
            insertedAt = replacementRange.location
            let updated = NSMutableAttributedString(attributedString: marked)
            updated.replaceCharacters(in: replacementRange, with: text)
            marked = updated
        } else {
            marked = text
        }
        let location = insertedAt + min(selectedRange.location, text.length)
        markedSelection = NSRange(location: location, length: min(selectedRange.length, marked.length - location))
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        marked = NSAttributedString()
        markedSelection = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func insertText(_ value: Any, replacementRange: NSRange) {
        let text = (value as? NSAttributedString)?.string ?? value as? String ?? ""
        unmarkText()
        send(text)
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), range.location != NSNotFound, range.location < marked.length else { return nil }
        let valid = NSIntersectionRange(range, NSRange(location: 0, length: marked.length))
        actualRange?.pointee = valid
        return marked.attributedSubstring(from: valid)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        var rect = cursorRect
        if hasMarkedText(), range.location != NSNotFound {
            let offset = min(range.location, marked.length)
            let prefix = (marked.string as NSString).substring(to: offset)
            rect.origin.x += (prefix as NSString).size(withAttributes: [.font: font]).width
            actualRange?.pointee = NSRange(location: offset, length: 0)
        }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard hasMarkedText(), let window else { return NSNotFound }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        guard abs(local.y - cursorRect.midY) <= cellHeight else { return NSNotFound }
        let value = marked.string as NSString
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value as String, attributes: [.font: font]))
        return CTLineGetStringIndexForPosition(line, CGPoint(x: local.x - cursorRect.minX, y: 0))
    }
}
