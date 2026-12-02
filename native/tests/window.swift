// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@main
struct WindowSmoke {
    @MainActor
    static func main() {
        do { try run() } catch {
            fputs(error.localizedDescription + "\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func run() throws {
        guard CommandLine.arguments.count == 2 else { throw fail("Expected path to the GenieTerm helper.") }
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        setenv("ZDOTDIR", profile.path, 1)
        setenv("SHELL", "/bin/zsh", 1)
        try "PROMPT='%# '; RPROMPT=; HISTFILE=/dev/null\n".write(to: profile.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = TerminalView(frame: window.contentView!.bounds, clipboard: clipboard)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        try view.open(helper: CommandLine.arguments[1])
        defer { view.close(); window.close() }

        func row(_ text: String) -> Int? {
            view.screen?.lines.firstIndex { $0.map(\.text).joined().trimmingCharacters(in: .whitespaces) == text }
        }
        func wait(_ condition: @autoclosure () -> Bool, _ description: String) throws {
            let deadline = Date(timeIntervalSinceNow: 12)
            while !condition() && deadline > Date() {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01),
                                             inMode: .default, dequeue: true) { app.sendEvent(event) }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            guard condition() else {
                let tail = view.screen?.lines.suffix(8).map { $0.map(\.text).joined() }.joined(separator: "\n") ?? "(no grid)"
                throw fail(description + " timed out. Window title: " + window.title + "\n" + tail)
            }
        }
        func press(_ code: UInt16, _ text: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            view.keyDown(with: event)
        }
        func pointer(_ type: NSEvent.EventType, _ col: Int, _ line: Int) -> NSEvent {
            let rect = view.cellRect(col: col, row: line)
            let p = view.convert(NSPoint(x: rect.minX + 0.01, y: rect.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let absent = NSRange(location: NSNotFound, length: 0)
        try wait(view.screen?.bracketedpaste == true, "Interactive zsh prompt")
        view.send("printf '%s\\n' '")
        view.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: absent)
        guard view.hasMarkedText(), view.selectedRange() == NSRange(location: 8, length: 0),
              !view.firstRect(forCharacterRange: view.markedRange(), actualRange: nil).isEmpty else {
            throw fail("IME pre-edit geometry or selection was lost.")
        }
        view.insertText("中文", replacementRange: absent)
        view.send("'\r")
        try wait(row("中文") != nil && view.screen?.latest?.exitcode == 0, "Committed Chinese text and command exit")
        let selectedRow = row("中文")!
        view.mouseDown(with: pointer(.leftMouseDown, 0, selectedRow))
        view.mouseDragged(with: pointer(.leftMouseDragged, 4, selectedRow))
        view.mouseUp(with: pointer(.leftMouseUp, 4, selectedRow))
        view.copy(nil)
        guard clipboard.string(forType: .string) == "中文" else { throw fail("Native selection/copy lost wide cells.") }

        clipboard.clearContents()
        clipboard.setString("printf '%s%s\\n' native- paste", forType: .string)
        view.paste(nil)
        press(36, "\r")
        try wait(row("native-paste") != nil, "Paste")
        view.send("printf '%s%s\\n' key- ay")
        press(123, String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        view.insertText("b", replacementRange: absent)
        press(36, "\r")
        try wait(row("key-aby") != nil, "Cursor editing")

        let oldSize = view.screen!.cols
        window.setContentSize(NSSize(width: 610, height: 360))
        try wait(view.screen!.cols != oldSize, "Window resize")
        view.send("stty size\r")
        let resized = view.screen!
        try wait(row("\(resized.rows) \(resized.cols)") != nil, "PTY and grid dimensions")
        view.send("seq 1 150\r")
        try wait(row("150") != nil && (view.screen?.history ?? 0) > 0, "Scrollback")
        view.send("printf '%s%s\\n' tail- marker\r")
        try wait(row("tail-marker") != nil && view.screen?.latest?.exitcode == 0, "Tail command block")
        view.previousCommand(nil)
        try wait((view.screen?.offset ?? 0) > 0, "Previous command navigation")
        view.nextCommand(nil)
        try wait(view.screen?.offset == 0, "Next command navigation")
        view.send("exit\r")
        try wait(view.screen?.exit != nil, "Shell exit")
        print("Native window passed IME client, CJK copy, paste, cursor editing, resize, command marks, scrollback and exit checks.")
    }

    private static func fail(_ description: String) -> NSError {
        NSError(domain: "GenieTermWindowSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
