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
    let shape: String
    let color: Int?
}

struct CommandMark: Decodable, Equatable {
    let streamid: String
    let row: Int
    let text: String
    let exitcode: Int?
    let running: Bool
    let started: Int64
    let directory: String
    var outputrow: Int?
    var endrow: Int?

    var failed: Bool { !running && (exitcode ?? 0) != 0 }
    var status: String { running ? "Running" : exitcode.map { "Exit \($0)" } ?? "Finished" }
}

private final class AskCommandButton: ChromeButton {
    let label: String
    init(_ label: String) {
        self.label = label
        super.init("sparkles", "\(label) with AI")
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        Chrome.accent.withAlphaComponent(hovered ? 0.23 : 0.1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        // Keep both verbs readable before giving up actions in a narrow split.
        let x: CGFloat = bounds.width < (label == "Explain" ? 70 : 47) ? 5 : 23
        if x == 23 { Chrome.symbol(symbol, Chrome.accent, x: 12, y: bounds.midY, size: 10) }
        Chrome.label(label, Chrome.accent, x: x, y: bounds.midY, width: bounds.width - x - 1,
                     size: 11, weight: .semibold)
    }
}

// Reused across commands. Hovering a command never scans retained scrollback.
private final class CommandToolbar: NSView {
    private var controls = [(String, ChromeButton, CGFloat)]()
    var perform: ((String) -> Void)?
    private var mark: CommandMark?
    private var metrics: (NSSize,Bool,Bool) = (.zero,false,false)
    private var labelWidth: CGFloat = 0
    private var feedback: String?
    private var clearMessage: DispatchWorkItem?
    override init(frame: NSRect) {
        super.init(frame: frame)
        for (action, icon, title) in [
            ("previous", "chevron.up", "Previous command"),
            ("next", "chevron.down", "Next command"),
            ("live", "arrow.down.to.line", "Jump past output"),
            ("rerun", "arrow.clockwise", "Run command again"),
            ("copy", "terminal", "Copy command"),
            ("output", "doc.on.doc", "Copy output"),
            ("inspector", "doc.text.magnifyingglass", "Inspect and find in output"),
        ] { add(action, ChromeButton(icon, title), 25) }
        add("explain", AskCommandButton("Explain"), 70)
        add("fix", AskCommandButton("Fix"), 47)
    }
    required init?(coder: NSCoder) { nil }
    private func add(_ name: String, _ button: ChromeButton, _ width: CGFloat) {
        button.invoke = { [weak self] in self?.perform?(name) }
        controls.append((name, button, width))
        addSubview(button)
    }
    func update(_ mark: CommandMark, ai: Bool, atPrompt: Bool) {
        // The anchor moves while output scrolls; the controls don't.
        if metrics == (bounds.size,ai,atPrompt), let old = self.mark, old.streamid == mark.streamid,
           old.text == mark.text, old.exitcode == mark.exitcode, old.running == mark.running { return }
        metrics = (bounds.size,ai,atPrompt)
        if self.mark?.streamid != mark.streamid { feedback = nil }
        self.mark = mark
        let stacked = bounds.height > 42
        var x = bounds.width - 6
        for (action, button, normalWidth) in controls.reversed() {
            let compact = stacked && bounds.width < 312 && button is AskCommandButton
            let width = compact ? normalWidth - 18 : normalWidth
            let show = (action != "fix" || (ai && mark.failed)) &&
                (action != "explain" || (ai && !mark.running))
            button.isHidden = !show || x - width < (stacked ? 3 : 110)
            guard !button.isHidden else { continue }
            button.isEnabled = (action != "rerun" || atPrompt) && (action != "output" || !mark.running)
            button.alphaValue = button.isEnabled ? 1 : 0.42
            button.frame = NSRect(x: x - width, y: 5, width: width, height: 24)
            x -= width + (width > 25 ? 4 : 0)
        }
        labelWidth = stacked ? bounds.width - 8 : x - 4
        toolTip = "\(mark.text) · \(mark.status) · Click to select output"
        setAccessibilityLabel("\(mark.status) · \(mark.text)")
        needsDisplay = true
    }
    func message(_ text: String) {
        clearMessage?.cancel()
        feedback = text
        needsDisplay = true
        let clear = DispatchWorkItem { [weak self] in self?.feedback = nil; self?.needsDisplay = true }
        clearMessage = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: clear)
    }
    override func mouseDown(with event: NSEvent) { perform?("select") }
    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        let tint: NSColor = mark.failed ? .systemRed : mark.running ? Chrome.accent :
            mark.exitcode == 0 ? .systemGreen : Chrome.secondary
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx:0.5,dy:0.5), xRadius:7, yRadius:7)
        Chrome.raised.setFill()
        shape.fill()
        (mark.failed ? tint.withAlphaComponent(0.38) : Chrome.line).setStroke()
        shape.stroke()
        let y = bounds.height - 17
        let finished = mark.exitcode == nil ? "minus.circle" : "checkmark.circle"
        Chrome.symbol(mark.failed ? "xmark" : mark.running ? "play.circle" : finished,
                      tint, x:17, y:y, size:mark.failed ? 11 : 14)
        if let feedback {
            Chrome.label(feedback, Chrome.text, x:32, y:y, width:labelWidth - 32)
        } else {
            let text = String(mark.text.prefix(160)).components(separatedBy: .newlines).joined(separator:" ")
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let line = NSAttributedString(string:text, attributes:[
                .paragraphStyle:style, .font:NSFont.monospacedSystemFont(ofSize:11,weight:.medium), .foregroundColor:Chrome.text,
            ])
            line.draw(in:NSRect(x:32,y:y,width:max(0,labelWidth - 34),height:14))
            Chrome.label(mark.status, mark.failed ? tint : Chrome.secondary, x:32, y:y-7, width:78, size:10.5)
        }
    }
}

struct ShellInput: Decodable, Equatable {
    let text: String
    let cursor: Int
}

struct Screen: Decodable {
    let cols, rows, offset, history: Int
    let foreground, background: Int
    let lines: [[ScreenRun]]
    let cursor: ScreenCursor
    let appcursor, bracketedpaste, altscreen: Bool
    let mouse, mousemotion, mousedrag, sgrmouse, utf8mouse, reportfocus: Bool
    let atprompt, replace: Bool
    let prompts: UInt64
    let shell, directory: String
    let input: ShellInput?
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

final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation, NSViewToolTipOwner {
    private var core: UnsafeMutableRawPointer?
    var suggestions: PromptSuggestions?
    var mirrored: ShellInput?
    var inspectMark: String?
    private var commandBar: CommandToolbar?
    private var pinnedMark: String?
    private var hoveredMark: String?
    private var motionArea: NSTrackingArea?
    private var wave: WaveTerminal?
    private var wake: ScreenWake?
    private(set) var screen: Screen?
    private(set) var windowTitle = "GenieTerm Preview"
    private(set) var tabTitle = "Terminal"
    var titleChanged: (() -> Void)?
    var presentTool: ((String) -> Void)?
    var openLink: ((String) -> Void)?
    var inputPeers: (() -> [TerminalView])?
    private let decoder = JSONDecoder()
    private let clipboard: NSPasteboard
    private var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var options: [String: Any] = [:]
    private var palette = [UInt32](repeating: .max, count: 18)
    private var theme = [String: Any]()
    private var selectionBackground: NSColor?
    private var cursorColor: NSColor?
    private var scrollback: UInt32 = 2000
    var fontSize: Double { Double(font.pointSize) }
    private var semantic: Bool { options["term:presentation"] as? String != "classic" }
    private var left: CGFloat { semantic ? 29 : 12 }
    private var top: CGFloat { 10 + (commandBar.map { $0.frame.maxY } ?? 0) }
    private lazy var cellWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
    private lazy var cellHeight = ceil(font.ascender - font.descender + font.leading + 1)
    private lazy var fonts = fontFaces()
    private var colors = [Int: NSColor]()
    private var requestedCols = 0, requestedRows = 0
    private var start: GridPoint?, end: GridPoint?
    private var keepSelection = false
    private var marked = NSAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    private var wheelRemainder: CGFloat = 0
    private var lastRead: TimeInterval = 0
    private var framePending = false
    private var deferredRead = false
    private var blink: Timer?
    private var cursorOff = false
    private var focused: Bool { window?.isKeyWindow == true && window?.firstResponder === self }
    private var reportedFocus: Bool?

    init(frame: NSRect, clipboard: NSPasteboard = .general) {
        self.clipboard = clipboard
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        screen?.atprompt == true && screen?.exit == nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard draggingEntered(sender) == .copy, let urls = sender.draggingPasteboard
            .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy({ $0.path.rangeOfCharacter(from: .controlCharacters) == nil }) else { return false }
        let paths = urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        send(paths.joined(separator: " ") + " ")
        return true
    }

    required init?(coder: NSCoder) {
        clipboard = .general
        super.init(coder: coder)
    }

    func resumeDisplay() {
        if window?.firstResponder === self { window?.title = windowTitle }
        if deferredRead { scheduleRead() }
        syncFocus()
    }

    private var shouldBlink: Bool {
        options["term:cursorblink"] as? Bool == true && core != nil && screen?.cursor.visible == true &&
            focused && screen?.exit == nil && !hasMarkedText()
    }

    private func updateBlink() {
        if cursorOff { cursorOff = false; setNeedsDisplay(cursorRect) }
        guard shouldBlink else {
            blink?.invalidate()
            blink = nil
            return
        }
        if let blink { blink.fireDate = Date(timeIntervalSinceNow: 0.55); return }
        blink = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard self.shouldBlink else { self.updateBlink(); return }
                self.cursorOff.toggle()
                self.setNeedsDisplay(self.cursorRect)
            }
        }
        blink?.tolerance = 0.05
    }

    private func fontFaces() -> [NSFont] {
        [font, NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask),
         NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask),
         NSFontManager.shared.convert(font, toHaveTrait: [.boldFontMask, .italicFontMask])]
    }

    func configure(settings: [String: Any], themes: [String: Any]) {
        options = settings
        updateBlink()
        let name = settings["term:theme"] as? String ?? ""
        theme = themes[name] as? [String: Any] ?? [:]
        updatePalette()
        setFontSize(settings["term:fontsize"] as? Double ?? 14)
        updateCommandBar()
        resizeGrid()
        updateGutter()
        suggestions?.enabled = settings["term:commandcomposer"] as? Bool != false
        suggestions?.inlineEnabled = settings["commandai:inline"] as? Bool != false
        if suggestions?.enabled == false { suggestions?.dismiss() }
        needsDisplay = true
    }

    private func themeRGB(_ key: String) -> UInt32? {
        guard let hex = theme[key] as? String, hex.first == "#", [7, 9].contains(hex.count) else { return nil }
        return UInt32(hex.dropFirst().prefix(6), radix: 16)
    }

    private func isLight(_ background: Int) -> Bool {
        let red = (background >> 16) & 255
        let green = (background >> 8) & 255
        let blue = background & 255
        return red * 299 + green * 587 + blue * 114 > 135_000
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePalette()
        needsDisplay = true
    }

    private func updatePalette() {
        let lightAppearance = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let light = themeRGB("background").map { isLight(Int($0)) } ?? lightAppearance
        let lightPalette: [UInt32] = [
            0x25262c, 0xb13243, 0x207341, 0x936411, 0x225ba6, 0x833fa5, 0x176e81, 0x747683,
            0x6a6d7b, 0xce3446, 0x16804b, 0xa76900, 0x176cc4, 0x9846bc, 0x047c8d, 0x90929c,
            0x24252b, 0xfafafb,
        ]
        let base = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
        let names = base + base.map { "bright" + $0.capitalized } + ["foreground", "background"]
        let colors = names.enumerated().map { index, key in
            themeRGB(key) ?? (light ? lightPalette[index] : UInt32.max)
        }
        cursorColor = themeRGB("cursor").map { color(Int($0)) }
        let selection = theme["selectionBackground"] as? String ?? ""
        let alpha = selection.count == 9 ? CGFloat(Int(selection.suffix(2), radix: 16) ?? 255) / 255 : 1
        selectionBackground = themeRGB("selectionBackground").map { color(Int($0)).withAlphaComponent(alpha) }
        let limit = UInt32(clamping: options["term:scrollback"] as? Int ?? 2000)
        if colors != palette || scrollback != limit {
            palette = colors
            scrollback = limit
            if let core { gt_configure(core, limit, colors) }
        }
    }

    func setFontSize(_ points: Double) {
        let size = max(6, min(points, 72))
        let family = options["term:fontfamily"] as? String ?? ""
        let custom = family.isEmpty ? nil : NSFont(name: family, size: size)
        let face = custom ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        guard face != font else { return }
        font = face
        fonts = fontFaces()
        cellWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        cellHeight = ceil(font.ascender - font.descender + font.leading + 1)
        resizeGrid()
        updateGutter()
        needsDisplay = true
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
        updatePalette()
        gt_configure(handle, scrollback, palette)
        readScreen()
    }

    func close() {
        guard let handle = core else { return }
        suggestions?.dismiss()
        suggestions = nil
        wave?.close()
        wave = nil
        core = nil
        updateBlink()
        gt_close(handle)
        wake = nil
    }

    func open(client: WaveClient, tabID: String, block: [String: Any]) throws {
        let (cols, rows) = gridSize()
        let delivery = ScreenWake { [weak self] in self?.scheduleRead() }
        guard let id = block["oid"] as? String,
              let handle = gt_open_external(UInt16(cols), UInt16(rows), wakeTerminal,
                                            Unmanaged.passUnretained(delivery).toOpaque()) else {
            throw NSError(domain: "GenieTerm", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot initialize terminal."])
        }
        wake = delivery
        core = handle
        requestedCols = cols
        requestedRows = rows
        configureInput(client: client, block: block)
        suggestions?.enabled = options["term:commandcomposer"] as? Bool != false
        suggestions?.inlineEnabled = options["commandai:inline"] as? Bool != false
        gt_configure(handle, scrollback, palette)
        let channel = WaveTerminal(client: client, tabID: tabID, blockID: id, terminal: handle,
                                   cols: UInt16(cols), rows: UInt16(rows))
        channel.effects = { [weak self] bell, text in
            guard let self else { return }
            if bell {
                if self.options["term:bellsound"] as? Bool == true { NSSound.beep() }
                if self.options["term:bellindicator"] as? Bool == true, !NSApp.isActive {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
            let mode = self.options["term:osc52"] as? String ?? "focus"
            let focused = self.window?.isKeyWindow == true && self.window?.firstResponder === self
            if let text, mode == "always" || (mode == "focus" && focused) {
                self.clipboard.clearContents()
                self.clipboard.setString(text, forType: .string)
            }
        }
        wave = channel
        readScreen()
        Task {
            guard wave === channel else { return }
            do { try await channel.start() } catch {
                guard wave === channel else { return }
                tabTitle = error.localizedDescription
                windowTitle = "GenieTerm Preview — " + tabTitle
                titleChanged?()
            }
        }
    }

    func reconnect() async throws { try await wave?.reconnect() }

    // Background output stays in Rust until a CLI query or cache eviction
    // explicitly needs its current state. Keep the next visible paint pending.
    func currentGrid() -> Screen? {
        guard window == nil, let core, let json = gt_snapshot(core) else { return screen }
        deferredRead = true
        defer { gt_free_string(json) }
        return try? decoder.decode(Screen.self, from: Data(bytes: json, count: strlen(json)))
    }

    var canSuspend: Bool {
        guard let grid = currentGrid(), !grid.altscreen, !hasMarkedText() else { return false }
        return grid.exit != nil || (grid.atprompt && grid.latest?.running != true)
    }

    private func gridSize() -> (Int, Int) {
        (min(65535, max(2, Int((bounds.width - left - 12) / cellWidth))),
         min(65535, max(2, Int((bounds.height - top - 10) / cellHeight))))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        suggestions?.dismiss()
        updateCommandBar()
        resizeGrid()
    }

    private func resizeGrid() {
        guard let core else { return }
        let (cols, rows) = gridSize()
        guard cols != requestedCols || rows != requestedRows else { return }
        requestedCols = cols
        requestedRows = rows
        clearSelection()
        if wave?.replayingSavedSize != true { gt_resize(core, UInt16(cols), UInt16(rows)) }
        wave?.resize(cols: UInt16(cols), rows: UInt16(rows))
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
        guard let window, !window.isMiniaturized, wave?.replayingSavedSize != true else {
            deferredRead = true
            return
        }
        deferredRead = false
        guard let json = gt_snapshot(core) else { return }
        defer { gt_free_string(json) }
        lastRead = ProcessInfo.processInfo.systemUptime
        guard let next = try? decoder.decode(Screen.self, from: Data(bytes: json, count: strlen(json))) else {
            windowTitle = "GenieTerm Preview — Invalid terminal snapshot"
            if window.firstResponder === self { window.title = windowTitle }
            return
        }
        let old = screen
        screen = next
        if old?.latest?.streamid != next.latest?.streamid {
            pinnedMark = nil
            hoveredMark = nil
        }
        if old?.commands != next.commands || old?.latest != next.latest || old?.atprompt != next.atprompt ||
            old?.altscreen != next.altscreen || old?.exit != next.exit {
            updateCommandBar()
        }
        if old?.cursor != next.cursor || old?.exit != next.exit { updateBlink(); setNeedsDisplay(cursorRect) }
        if old?.reportfocus != next.reportfocus { syncFocus() }
        if old?.commands != next.commands { updateGutter() }
        didUpdateInput(old: old, next: next)
        if old?.latest?.text != next.latest?.text || old?.latest?.running != next.latest?.running ||
            old?.latest?.exitcode != next.latest?.exitcode || old?.exit != next.exit || old?.directory != next.directory {
            if let reason = next.exit {
                tabTitle = reason.isEmpty ? "Session ended" : reason
                windowTitle = "GenieTerm Preview — " + tabTitle
            } else if let command = next.latest, !command.text.isEmpty {
                let text = command.text.components(separatedBy: .controlCharacters).joined(separator: " ")
                let status = command.running ? "running" : command.exitcode.map { "exit " + String($0) }
                tabTitle = String(text.prefix(48))
                windowTitle = "GenieTerm Preview — " + String(text.prefix(100)) + (status.map { "  ·  " + $0 } ?? "")
            } else {
                tabTitle = "Terminal"
                windowTitle = "GenieTerm Preview"
            }
            if window.firstResponder === self { window.title = windowTitle }
            titleChanged?()
        }
        guard let old, old.rows == next.rows, old.cols == next.cols,
              old.altscreen == next.altscreen else {
            clearSelection()
            if let page = ToolPanels.shared.surface(in: window)?.current, page.anchor === self {
                page.gridChanged()
            }
            needsDisplay = true
            return
        }
        if old.background != next.background { needsDisplay = true }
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

    private func drawRun(_ run: ScreenRun, row: Int, foreground: NSColor? = nil) {
        let face = fonts[(run.bold ? 1 : 0) + (run.italic ? 2 : 0)]
        var attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: foreground ?? color(run.fg), .ligature: 0, .kern: 0]
        if run.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if run.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let rect = cellRect(col: run.col, row: row, width: run.width)
        (run.text as NSString).draw(at: rect.origin, withAttributes: attrs)
    }

    private func markerRect(_ row: Int) -> NSRect {
        NSRect(x: 3, y: rowRect(row).minY, width: left - 4, height: cellHeight)
    }

    private func drawMarker(_ mark: CommandMark, screen: Screen) {
        let light = isLight(screen.background)
        let tint: NSColor
        let failed = !mark.running && (mark.exitcode ?? 0) != 0
        if mark.running { tint = color(light ? 0x3a62c8 : 0x96b1ff) }
        else if failed { tint = color(light ? 0xc73448 : 0xff858f) }
        else if mark.exitcode == 0 { tint = color(light ? 0x11714b : 0x70d7ad) }
        else { tint = color(screen.foreground).withAlphaComponent(0.65) }
        let frame = markerRect(mark.row)
        let radius = min(7, (cellHeight - 1) / 2)
        let point = { (x: CGFloat, y: CGFloat) in NSPoint(x: frame.midX + x * radius, y: frame.midY + y * radius) }
        let circle = NSBezierPath(ovalIn: NSRect(origin: point(-1, -1), size: NSSize(width: radius * 2, height: radius * 2)))
        (failed ? tint : tint.withAlphaComponent(0.16)).setFill()
        circle.fill()
        let symbol = NSBezierPath()
        symbol.lineWidth = min(1.6, radius / 4)
        symbol.lineCapStyle = .round
        symbol.lineJoinStyle = .round
        if mark.running {
            tint.setStroke()
            circle.stroke()
            symbol.move(to: point(0, -0.55))
            symbol.line(to: point(0, 0))
            symbol.line(to: point(0.36, 0.22))
        } else if failed {
            symbol.move(to: point(-0.36, -0.36))
            symbol.line(to: point(0.36, 0.36))
            symbol.move(to: point(-0.36, 0.36))
            symbol.line(to: point(0.36, -0.36))
        } else if mark.exitcode == 0 {
            symbol.move(to: point(-0.48, 0))
            symbol.line(to: point(-0.14, 0.34))
            symbol.line(to: point(0.48, -0.36))
        } else {
            symbol.move(to: point(-0.36, 0))
            symbol.line(to: point(0.36, 0))
        }
        (failed ? color(screen.background) : tint).setStroke()
        symbol.stroke()
    }

    private func drawCursor(_ screen: Screen) {
        let cursor = screen.cursor
        let tint = cursor.color.map(color) ?? cursorColor ?? color(screen.foreground)
        let shape = cursor.shape == "block" ? (options["term:cursor"] as? String ?? "block") : cursor.shape
        let rect = cursorRect
        if !focused || shape == "outline" {
            tint.withAlphaComponent(0.52).setStroke()
            NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            return
        }
        tint.setFill()
        switch shape {
        case "bar": NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height).fill()
        case "underline": NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2).fill()
        default:
            rect.fill()
            if let run = screen.lines[cursor.row].first(where: { ($0.col..<($0.col + $0.width)).contains(cursor.col) }) {
                NSGraphicsContext.saveGraphicsState()
                rect.clip()
                drawRun(run, row: cursor.row, foreground: color(screen.background))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // AppKit can hand us a dirty rect extending into the pane header.
        bounds.clip()
        let background = screen?.background ?? (palette[17] == .max ? 0x121215 : Int(palette[17]))
        color(background).setFill()
        dirtyRect.fill()
        guard let screen else { return }
        let first = max(0, Int(floor((dirtyRect.minY - top) / cellHeight)))
        let limit = min(screen.lines.count, Int(ceil((dirtyRect.maxY - top) / cellHeight)))
        guard limit > first else { return }
        let selection = selectedPoints
        if semantic {
            for (index,mark) in screen.commands.enumerated() where mark.row < limit {
                let next = index + 1 < screen.commands.count ? screen.commands[index+1].row :
                    (screen.atprompt ? screen.cursor.row : screen.cursor.row + 1)
                let end = max(mark.row + 1, min(next, screen.rows))
                if mark.failed && end > first {
                    var rect = rowRect(mark.row).insetBy(dx:5,dy:0)
                    rect.size.height = cellHeight * CGFloat(end - mark.row)
                    color(isLight(background) ? 0xc73448 : 0xff776a).withAlphaComponent(0.085).setFill()
                    NSBezierPath(roundedRect:rect,xRadius:4,yRadius:4).fill()
                }
                if mark.row >= first { drawMarker(mark, screen: screen) }
            }
        }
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
                        let fill = selectionBackground ?? color(isLight(background) ? 0x416ad8 : 0x729dff)
                            .withAlphaComponent(isLight(background) ? 0.24 : 0.34)
                        fill.setFill()
                        cellRect(col: lo, row: row, width: hi - lo).fill()
                    }
                }
            }
            for run in runs { drawRun(run, row: row) }
        }
        let cursor = screen.cursor
        if cursor.visible && !cursorOff && !hasMarkedText() && screen.exit == nil && (first..<limit).contains(cursor.row) {
            drawCursor(screen)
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
        keepSelection = false
        if reportMouse(event, button: 0) { return }
        if let mark = marker(at: convert(event.locationInWindow, from: nil)) {
            keepSelection = true
            hoveredMark = nil
            pinnedMark = mark.streamid
            updateCommandBar()
            if event.clickCount >= 2 { commandAction("inspector") }
            return
        }
        let point = pointAt(event)
        if event.modifierFlags.contains(.command) || event.clickCount >= 2, let screen, let core {
            let visible = point.row + screen.offset
            let col = min(screen.cols - 1, max(0, Int(floor((convert(event.locationInWindow, from: nil).x - left) / cellWidth))))
            if event.modifierFlags.contains(.command), let url = gt_link(core, Int32(point.row), UInt16(clamping: col)) {
                defer { gt_free_string(url) }
                openLink?(String(cString: url))
                return
            }
            var chars = Array(repeating: " ", count: screen.cols)
            for run in screen.lines[visible] where run.col + run.width <= chars.count {
                if run.text.count == run.width {
                    for (index, ch) in run.text.enumerated() { chars[run.col + index] = String(ch) }
                } else {
                    chars[run.col] = run.text
                    if run.width == 2 { chars[run.col + 1] = "" }
                }
            }
            var first = col, limit = col + 1
            if event.clickCount >= 3 { first = 0; limit = screen.cols }
            else {
                while first > 0, chars[first - 1] != " " { first -= 1 }
                while limit < chars.count, chars[limit] != " " { limit += 1 }
            }
            if event.modifierFlags.contains(.command) {
                let word = chars[first..<limit].joined().trimmingCharacters(in: CharacterSet(charactersIn: "\"'()<>,"))
                openLink?(word)
                return
            }
            keepSelection = true
            start = GridPoint(col: first, row: point.row)
            end = GridPoint(col: limit, row: point.row)
            needsDisplay = true
            return
        }
        pinnedMark = nil
        hoveredMark = screen?.commands.last { $0.row == point.row + (screen?.offset ?? 0) }?.streamid
        updateCommandBar()
        if !event.modifierFlags.contains(.shift) || start == nil { start = point }
        end = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if reportMouse(event, button: 32) { return }
        keepSelection = false
        end = pointAt(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if reportMouse(event, button: 0, released: true) { return }
        if !keepSelection { end = pointAt(event) }
        if options["term:copyonselect"] as? Bool == true, selectedPoints != nil { copy(nil) }
        needsDisplay = true
    }

    override func resetCursorRects() {
        let width = semantic ? min(bounds.width, left) : 0
        addCursorRect(NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height), cursor: .iBeam)
        if semantic, let screen {
            for mark in screen.commands { addCursorRect(markerRect(mark.row), cursor: .pointingHand) }
        }
    }

    private func marker(at point: NSPoint) -> CommandMark? {
        guard semantic, point.x < left else { return nil }
        return screen?.commands.last { markerRect($0.row).contains(point) }
    }

    private func updateGutter() {
        removeAllToolTips()
        if semantic, let screen {
            for mark in screen.commands { addToolTip(markerRect(mark.row), owner: self, userData: nil) }
        }
        window?.invalidateCursorRects(for: self)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let mark = marker(at: point) else { return "" }
        let status = mark.running ? "Running" : mark.exitcode.map { "Exit \($0)" } ?? "Exit status unknown"
        return "\(status) · Click to select command · Double-click to inspect output"
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let motionArea { removeTrackingArea(motionArea) }
        motionArea = nil
        guard screen?.mousemotion == true || commandBar != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        motionArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if reportMouse(event, button: 35) { return }
        let point = convert(event.locationInWindow, from: nil)
        guard pinnedMark == nil, commandBar != nil, point.y >= top, point.x < left,
              let mark = marker(at: point), mark.streamid != hoveredMark else { return }
        hoveredMark = mark.streamid
        updateCommandBar()
    }
    override func mouseExited(with event: NSEvent) {
        guard hoveredMark != nil else { return }
        hoveredMark = nil
        updateCommandBar()
    }
    override func otherMouseDown(with event: NSEvent) { _ = reportMouse(event, button: 1) }
    override func otherMouseDragged(with event: NSEvent) { _ = reportMouse(event, button: 33) }
    override func otherMouseUp(with event: NSEvent) { _ = reportMouse(event, button: 1, released: true) }
    override func rightMouseDragged(with event: NSEvent) { _ = reportMouse(event, button: 34) }
    override func rightMouseUp(with event: NSEvent) { _ = reportMouse(event, button: 2, released: true) }
    override func rightMouseDown(with event: NSEvent) {
        if reportMouse(event, button: 2) { return }
        window?.makeFirstResponder(self)
        if options["app:rightclickpaste"] as? Bool == true && !event.modifierFlags.contains(.shift) {
            paste(nil)
            return
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for (title, action) in [("Inspect Command Output", "inspector"), ("Find in Terminal", "search"),
                                ("Command History", "history"), ("Explain Selection", "explain")] {
            let item = menu.addItem(withTitle: title, action: #selector(openTool(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func openTool(_ item: NSMenuItem) {
        if let action = item.representedObject as? String { presentTool?(action) }
    }

    private func reportMouse(_ event: NSEvent, button: Int, released: Bool = false) -> Bool {
        guard let screen, screen.mouse && !event.modifierFlags.contains(.shift) else { return false }
        if (button == 35 && !screen.mousemotion) || ((32...34).contains(button) && !screen.mousedrag) { return true }
        let point = convert(event.locationInWindow, from: nil)
        let x = max(1, min(screen.cols, Int(floor((point.x - left) / cellWidth)) + 1))
        let y = max(1, min(screen.rows, Int(floor((point.y - top) / cellHeight)) + 1))
        let mods = (event.modifierFlags.contains(.option) ? 8 : 0) + (event.modifierFlags.contains(.control) ? 16 : 0)
        if screen.sgrmouse {
            send("\u{1b}[<\(button + mods);\(x);\(y)" + (released ? "m" : "M"))
        } else {
            let code = (released ? 3 : button) + mods
            let limit = screen.utf8mouse ? 2015 : 223
            guard max(x, y) <= limit else { return true }
            if screen.utf8mouse {
                send("\u{1b}[M" + [code, x, y].map { String(UnicodeScalar($0 + 32)!) }.joined())
            } else {
                sendBytes(Data([27, 91, 77, UInt8(code + 32), UInt8(x + 32), UInt8(y + 32)]))
            }
        }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(syncFocus), name: name, object: window) }
        }
        syncFocus()
    }

    @objc private func syncFocus() {
        updateBlink()
        setNeedsDisplay(cursorRect)
        guard let core, screen?.reportfocus == true, screen?.exit == nil else { reportedFocus = nil; return }
        guard reportedFocus != focused else { return }
        reportedFocus = focused
        // Focus reports are protocol events. They must not clear the selection
        // or pull a reader back to the live prompt.
        write(Data((focused ? "\u{1b}[I" : "\u{1b}[O").utf8), to: core)
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.syncFocus() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        suggestions?.dismiss()
        DispatchQueue.main.async { [weak self] in self?.syncFocus() }
        return super.resignFirstResponder()
    }

    override func scrollWheel(with event: NSEvent) {
        suggestions?.dismiss()
        guard let core else { return }
        wheelRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellHeight : event.scrollingDeltaY
        let lines = Int32(clamping: Int(wheelRemainder))
        guard lines != 0 else { return }
        wheelRemainder -= CGFloat(lines)
        if screen?.mouse == true && !event.modifierFlags.contains(.shift) {
            for _ in 0..<min(abs(Int(lines)), 100) { _ = reportMouse(event, button: lines > 0 ? 64 : 65) }
            return
        }
        if screen?.altscreen == true {
            let direction = lines > 0 ? "A" : "B"
            let sequence = (screen?.appcursor == true ? "\u{1b}O" : "\u{1b}[") + direction
            send(String(repeating: sequence, count: min(abs(Int(lines)), 100)))
        } else {
            gt_scroll(core, lines)
        }
    }

    private var toolbarMark: CommandMark? {
        guard let screen, !screen.altscreen, semantic else { return nil }
        if let target = pinnedMark ?? hoveredMark,
           let mark = screen.commands.first(where: { $0.streamid == target }) { return mark }
        if screen.offset > 0, let first = screen.commands.first { return first }
        return screen.latest
    }

    func activeCommand() -> CommandMark? {
        guard let id = inspectMark ?? toolbarMark?.streamid ?? screen?.latest?.streamid else { return nil }
        return retainedCommands().first { $0.streamid == id }
    }

    private func updateCommandBar() {
        let previous = top
        defer {
            if top != previous { resizeGrid(); updateTrackingAreas(); updateGutter(); needsDisplay = true }
        }
        guard let mark = toolbarMark, !mark.text.isEmpty, bounds.height >= 130, bounds.width >= 190 else {
            commandBar?.removeFromSuperview()
            commandBar = nil
            return
        }
        let bar = commandBar ?? CommandToolbar(frame:.zero)
        if commandBar == nil {
            commandBar = bar
            bar.perform = { [weak self] in self?.commandAction($0) }
            addSubview(bar, positioned:.below, relativeTo:nil)
        }
        bar.frame = NSRect(x:8, y:6, width:bounds.width - 16, height:bounds.width < 440 ? 64 : 34)
        bar.update(mark, ai: options["term:commandcomposer"] as? Bool != false,
                   atPrompt: screen?.atprompt == true && screen?.exit == nil)
    }

    func commandAction(_ action: String) {
        guard let mark = toolbarMark else { return }
        suggestions?.dismiss()
        window?.makeFirstResponder(self)
        pinnedMark = mark.streamid
        hoveredMark = nil
        func copyValue(_ value: String, _ feedback: String) {
            guard !value.isEmpty else { commandBar?.message("No output"); return }
            clipboard.clearContents()
            clipboard.setString(value, forType:.string)
            commandBar?.message(feedback)
        }
        switch action {
        case "copy": copyValue(mark.text, "Copied command")
        case "rerun": if !insertCommand(mark.text, run:true) { commandBar?.message("Prompt unavailable") }
        case "previous": previousCommand(nil)
        case "next": nextCommand(nil)
        case "live": jump(to:0)
        case "inspector", "explain", "fix":
            inspectMark = mark.streamid
            presentTool?(action)
        case "output", "select":
            guard let retained = activeCommand() else { commandBar?.message("Output expired"); return }
            if action == "output" { copyValue(output(of: retained, limit:nil), "Copied output") }
            else { jump(to:retained) }
        default: break
        }
    }

    private func moveCommand(_ direction: Int) {
        let marks = retainedCommands()
        let target = pinnedMark ?? hoveredMark
        if let target, let i = marks.firstIndex(where:{ $0.streamid == target }) {
            if marks.indices.contains(i + direction) { jump(to: marks[i + direction]) }
            else if direction > 0 { jump(to:0) }
        } else if let core {
            gt_jump_command(core, Int32(direction))
        }
    }

    @objc func previousCommand(_ sender: Any?) { moveCommand(-1) }
    @objc func nextCommand(_ sender: Any?) { moveCommand(1) }

    func retainedCommands() -> [CommandMark] {
        guard let core, let result = gt_retained_commands(core) else { return [] }
        defer { gt_free_string(result) }
        return (try? decoder.decode([CommandMark].self, from: Data(bytes: result, count: strlen(result)))) ?? []
    }

    func jump(to row: Int) {
        if screen?.rows != requestedRows || screen?.cols != requestedCols { readScreen() }
        guard let core, let screen else { return }
        pinnedMark = nil
        hoveredMark = nil
        clearSelection()
        gt_scroll(core, Int32(clamping: -row - screen.offset))
        readScreen()
        updateCommandBar()
    }

    func jump(to command: CommandMark) {
        guard let range = commandRows(command) else { return }
        jump(to:command.row)
        pinnedMark = command.streamid
        selectRows(range.isEmpty ? command.row..<max(command.row + 1, range.lowerBound) : range)
        updateCommandBar()
    }

    func selectRows(_ rows: Range<Int>) {
        guard let screen, !rows.isEmpty else { return }
        start = GridPoint(col:0, row:rows.lowerBound)
        end = GridPoint(col:screen.cols, row:rows.upperBound - 1)
        needsDisplay = true
    }

    @discardableResult
    func find(_ query: String, direction: Int, reset: Bool = false) -> Bool {
        guard let core, let screen, !query.isEmpty else { clearSelection(); return false }
        let backwards = direction < 0
        let origin: GridPoint
        if !reset, let (a,b) = selectedPoints {
            origin = backwards ? GridPoint(col:a.col - 1,row:a.row) : b
        } else {
            origin = backwards ? GridPoint(col:screen.cols-1,row:screen.rows-1-screen.offset) :
                GridPoint(col:0,row:-screen.offset)
        }
        guard let raw = gt_find(core,query,Int32(clamping:origin.row),Int32(clamping:origin.col),backwards) else {
            clearSelection()
            return false
        }
        defer { gt_free_string(raw) }
        guard let hit = try? decoder.decode([Int].self,from:Data(bytes:raw,count:strlen(raw))), hit.count == 4 else { return false }
        jump(to:hit[0] - screen.rows / 2)
        start = GridPoint(col:hit[1],row:hit[0])
        end = GridPoint(col:hit[3],row:hit[2])
        needsDisplay = true
        if let window, let stack = ToolPanels.shared.surface(in:window), stack.current?.title == "Find in Terminal" {
            let first = rowRect(hit[0] + (self.screen?.offset ?? 0))
            let lower = first.minY < 104 && first.midY < bounds.midY
            if lower != stack.current?.lowerFind {
                stack.current?.lowerFind = lower
                stack.needsLayout = true
            }
        }
        return true
    }

    func capturedText(from first: Int, to last: Int, grid: Screen? = nil, limit: Int? = 262144) -> String {
        // A preview can skip older rows. Explicit copies may include all retained output.
        let start = limit.map { max(first,last - $0) } ?? first
        guard let core, let screen = grid ?? screen, first <= last,
              let str = gt_text_range(core, 0, Int32(clamping: start + screen.offset),
                                      Int32(screen.cols), Int32(clamping: last + screen.offset)) else { return "" }
        defer { gt_free_string(str) }
        let text = String(cString:str)
        guard let limit, text.utf8.count > limit else { return text }
        return String(text.suffix(limit))
    }

    func search(_ query: String, rows: Range<Int>) -> [[Int]] {
        guard let core, let json = gt_search(core, query, Int32(clamping: rows.lowerBound), Int32(clamping: rows.upperBound)) else { return [] }
        defer { gt_free_string(json) }
        return (try? decoder.decode([[Int]].self, from: Data(bytes: json, count: strlen(json)))) ?? []
    }

    var selectedText: String {
        guard let core, let screen, let (a, b) = selectedPoints,
              let str = gt_text_range(core, Int32(a.col), Int32(clamping: a.row + screen.offset),
                                      Int32(b.col), Int32(clamping: b.row + screen.offset)) else { return "" }
        defer { gt_free_string(str) }
        return String(cString: str)
    }

    @objc func copy(_ sender: Any?) {
        guard selectedPoints != nil else { return }
        var text = selectedText
        if options["term:trimtrailingwhitespace"] as? Bool == true {
            text = text.replacingOccurrences(of: #"(?m)[ \t]+$"#, with: "", options: .regularExpression)
        }
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
    }

    override func selectAll(_ sender: Any?) {
        guard let screen else { return }
        start = GridPoint(col: 0, row: -screen.history)
        end = GridPoint(col: screen.cols, row: screen.rows - 1)
        needsDisplay = true
    }

    @objc func paste(_ sender: Any?) {
        guard let text = clipboard.string(forType: .string) else { return }
        pasteText(text)
        for peer in inputPeers?() ?? [] { peer.pasteText(text) }
    }

    private func pasteText(_ value: String) {
        var text = value.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if screen?.bracketedpaste == true && options["term:allowbracketedpaste"] as? Bool != false {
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
        suggestions?.submittedInput(text)
        trackPromptInput(text)
        sendBytes(Data(text.utf8))
    }

    private func sendBytes(_ data: Data) {
        guard let core, !data.isEmpty, screen?.exit == nil else { return }
        if hoveredMark != nil || pinnedMark != nil {
            hoveredMark = nil
            pinnedMark = nil
            updateCommandBar()
        }
        clearSelection()
        if (screen?.offset ?? 0) > 0 { gt_scroll(core, -Int32.max) }
        write(data, to: core)
    }

    private func write(_ data: Data, to core: UnsafeMutableRawPointer) {
        if let wave { wave.input(data) }
        else { data.withUnsafeBytes { gt_input(core, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) } }
    }

    private func typeText(_ text: String, event: NSEvent? = nil) {
        send(text)
        for peer in inputPeers?() ?? [] {
            let translated = event.flatMap { TerminalKeys.sequence(for: $0, appCursor: peer.screen?.appcursor == true) }
            peer.send(translated ?? text)
        }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { interpretKeyEvents([event]); return }
        if suggestions?.consume(event) == true { return }
        if event.keyCode == 36, event.modifierFlags.contains(.shift), options["term:shiftenternewline"] as? Bool != false {
            typeText("\n")
            return
        }
        if event.modifierFlags.intersection([.option, .command, .control]) == .option,
           options["term:macoptionismeta"] as? Bool == true, let raw = event.charactersIgnoringModifiers,
           let byte = raw.utf8.first, (32..<127).contains(byte) {
            typeText("\u{1b}" + raw)
            return
        }
        if let bytes = TerminalKeys.sequence(for: event, appCursor: screen?.appcursor == true) {
            typeText(bytes, event: event)
        } else if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
        } else {
            interpretKeyEvents([event])
        }
    }

    override func doCommand(by selector: Selector) {
        switch NSStringFromSelector(selector) {
        case "insertNewline:", "insertLineBreak:": typeText("\r")
        case "insertTab:": typeText("\t")
        case "insertBacktab:": typeText("\u{1b}[Z")
        case "deleteBackward:": typeText("\u{7f}")
        case "deleteForward:": typeText("\u{1b}[3~")
        case "cancelOperation:": typeText("\u{1b}")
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
        suggestions?.dismiss()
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
        updateBlink()
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        marked = NSAttributedString()
        markedSelection = NSRange(location: 0, length: 0)
        updateBlink()
        needsDisplay = true
    }

    func insertText(_ value: Any, replacementRange: NSRange) {
        let text = (value as? NSAttributedString)?.string ?? value as? String ?? ""
        unmarkText()
        typeText(text)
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
