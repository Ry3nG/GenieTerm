// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@main
struct WindowSmoke {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--published-update" {
            Task {
                do { try await testPublishedNativeUpdate(); exit(0) }
                catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            }
            RunLoop.main.run()
            exit(1)
        }
        if CommandLine.arguments.last == "--workspace" {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task {
                do {
                    try await testIntegration()
                    exit(0)
                } catch {
                    fputs(error.localizedDescription + "\n", stderr)
                    exit(1)
                }
            }
            app.run()
            return
        }
        do { try run() } catch {
            fputs(error.localizedDescription + "\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func run() throws {
        guard CommandLine.arguments.count == 2 else { throw fail("Expected path to the GenieTerm helper.") }
        try testNativeUpdates()
        // Verify Kitty keyboard protocol, macOS line-editing, and CoreText font fallback resolution.
        func syntheticKey(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ raw: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: raw,
                             charactersIgnoringModifiers: raw, isARepeat: false, keyCode: code)!
        }
        guard TerminalKeys.sequence(for: syntheticKey(53, [], "\u{1b}"), appCursor: false, kittyFlags: 1) == "\u{1b}[27u",
              TerminalKeys.sequence(for: syntheticKey(36, [.shift], "\r"), appCursor: false, kittyFlags: 1) == "\u{1b}[13;2u",
              TerminalKeys.sequence(for: syntheticKey(34, [.control], "i"), appCursor: false, kittyFlags: 1) == "\u{1b}[105;5u",
              TerminalKeys.macLineEdit(for: syntheticKey(123, [.command], "")) == "\u{01}",
              TerminalKeys.macLineEdit(for: syntheticKey(124, [.command], "")) == "\u{05}",
              TerminalKeys.macLineEdit(for: syntheticKey(51, [.command], "\u{7f}")) == "\u{15}" else {
            throw fail("Kitty keyboard protocol or macOS line-editing sequence mismatch.")
        }
        let resolvedFont = TerminalRenderer.resolveFont(family: "NoSuchFontFamilyXYZ, Menlo", size: 14)
        guard resolvedFont.familyName?.contains("Menlo") == true else {
            throw fail("Font family fallback resolution did not pick Menlo: \(resolvedFont.fontName)")
        }
        let lineHeightCheck = try SettingsEdits.values(["term:lineheight": "1.25"])
        guard lineHeightCheck["term:lineheight"] as? Double == 1.25 else {
            throw fail("Line height setting did not validate.")
        }
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        setenv("HOME", profile.path, 1)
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
        let helper = CommandLine.arguments[1]
        let tabs = TerminalTabs(frame: window.contentView!.bounds)
        window.contentView = tabs
        window.makeKeyAndOrderFront(nil)
        let view = try tabs.open(helper: helper, clipboard: clipboard)
        defer { tabs.closeAll(); window.close() }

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
        guard let mark = view.screen?.commands.last else { throw fail("No visible command badge.") }
        let cell = view.cellRect(col: 0, row: mark.row)
        let badge = NSPoint(x: cell.minX / 2, y: cell.midY)
        guard view.view(view, stringForToolTip: 0, point: badge, userData: nil).hasPrefix("Exit 0") else {
            throw fail("The command gutter lost its status.")
        }
        view.commandAction("copy")
        guard clipboard.string(forType:.string) == mark.text else { throw fail("Toolbar copied a different command") }
        view.commandAction("output")
        guard clipboard.string(forType:.string)?.trimmingCharacters(in: .whitespacesAndNewlines) == "中文" else {
            throw fail("Toolbar lost the original output or included a prompt")
        }
        view.commandAction("select")
        guard view.selectedText.contains("中文") else { throw fail("Command selection did not reach its output") }
        guard view.find("中文",direction:1,reset:true), view.selectedText == "中文",
              view.find("中文",direction:-1), view.selectedText == "中文",
              !view.find("missing-\(UUID())",direction:1,reset:true), view.selectedText.isEmpty,
              !view.find("",direction:1) else { throw fail("Find did not highlight the matching cells") }
        let rect = NSRect(x:0,y:0,width:320,height:180)
        for y in [10,75,150] {
            let caret = NSRect(x:298,y:y,width:10,height:20)
            guard let frame = PromptSuggestions.frame(in:rect,caret:caret,count:12),
                  rect.contains(frame), !caret.intersects(frame) else { throw fail("Completion covered the prompt") }
        }
        let config: ToolData = ["settings":["commandai:engine":"local","commandai:includeoutput":false,"term:commandcomposer":true],
                                "connections":["private":["term:commandcomposer":false]]]
        func historyFailure(_ code: Int?, _ status: String) -> String? {
            HistoryEntry(id:"1",blockid:"b",tabid:"t",commandblockid:0,command:"hi",connection:"",cwd:"~",
                         shell:"zsh",startts:0,donets:0,exitcode:code,status:status).failureLabel
        }
        guard historyFailure(127,"failed") == "Exit 127", historyFailure(nil,"failed") == "Failed",
              historyFailure(0,"success") == nil, historyFailure(nil,"unknown") == nil else {
            throw fail("Command history lost the failure status")
        }
        let ai = CommandAIOptions(config,host:"")
        guard !ai.includeOutput, ai.shouldSubmit(mode:"fix",command:"hi",selection:""),
              !ai.shouldSubmit(mode:"compose",command:"hi",selection:""),
              !CommandAIOptions(config,host:"",meta:["term:commandcomposer":false]).enabled,
              !CommandAIOptions(config,host:"private").shouldSubmit(mode:"explain",command:"hi",selection:"") else {
            throw fail("Inline AI ignored context or host preferences")
        }
        view.appearance = NSAppearance(named: .aqua)
        try wait(view.screen?.background == 0xfafafb, "Light terminal surface")
        view.configure(settings: ["term:theme": "custom"], themes: ["custom": ["background": "#242013"]])
        view.appearance = NSAppearance(named: .darkAqua)
        try wait(view.screen?.background == 0x242013, "Custom theme across appearance changes")
        view.configure(settings: [:], themes: [:])
        try wait(view.screen?.background == 0x121215, "Dark terminal surface")
        let selectedRow = row("中文")!
        view.mouseDown(with: pointer(.leftMouseDown, 0, selectedRow))
        view.mouseDragged(with: pointer(.leftMouseDragged, 4, selectedRow))
        view.mouseUp(with: pointer(.leftMouseUp, 4, selectedRow))
        view.copy(nil)
        guard clipboard.string(forType: .string) == "中文" else { throw fail("Native selection/copy lost wide cells.") }

        clipboard.clearContents()
        clipboard.setString("printf '%s%s\\n' native- paste", forType: .string)
        view.configure(settings: ["app:rightclickpaste": true, "term:cursorblink": true], themes: [:])
        view.rightMouseDown(with: pointer(.rightMouseDown, 0, selectedRow))
        press(36, "\r")
        try wait(row("native-paste") != nil, "Right-click paste")
        view.configure(settings: [:], themes: [:])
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
        view.clearTerminal()
        try wait(view.screen?.history == 0, "Clear scrollback (Cmd+K)")
        view.send("seq 1 150\r")
        try wait(row("150") != nil && (view.screen?.history ?? 0) > 0, "Scrollback after clear")
        view.send("printf '%s%s\\n' tail- marker\r")
        try wait(row("tail-marker") != nil && view.screen?.latest?.exitcode == 0, "Tail command block")
        view.previousCommand(nil)
        try wait((view.screen?.offset ?? 0) > 0, "Previous command navigation")
        // Option-click while scrolled away from the live prompt must not crash.
        let optRect = view.cellRect(col: 2, row: 2)
        let optPoint = view.convert(NSPoint(x: optRect.minX + 0.01, y: optRect.midY), to: nil)
        let optDown = NSEvent.mouseEvent(with: .leftMouseDown, location: optPoint, modifierFlags: [.option], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let optUp = NSEvent.mouseEvent(with: .leftMouseUp, location: optPoint, modifierFlags: [.option], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        view.mouseDown(with: optDown)
        view.mouseUp(with: optUp)
        view.nextCommand(nil)
        try wait(view.screen?.offset == 0, "Next command navigation")
        view.send("/usr/bin/vim -Nu NONE -i NONE -n \"$HOME/terminal-test.txt\"\r")
        try wait(view.screen?.altscreen == true, "Vim alternate screen")
        view.send("i原生终端")
        press(53, "\u{1b}")
        view.send(":wq\r")
        try wait(view.screen?.altscreen == false && view.screen?.latest?.exitcode == 0, "Vim exit and main grid")
        let saved = try String(contentsOf: profile.appendingPathComponent("terminal-test.txt"), encoding: .utf8)
        guard saved == "原生终端\n" else { throw fail("Vim did not save the entered Unicode text.") }
        view.send("while [[ ! -f \"$HOME/tab-go\" ]]; do sleep 0.05; done; printf '%s%s\\n' hidden- output; touch \"$HOME/tab-finished\"\r")
        let second = try tabs.open(helper: helper, clipboard: clipboard)
        try wait(second.screen?.bracketedpaste == true, "Second tab shell")
        guard view.window == nil, second.window === window, window.firstResponder === second else {
            throw fail("Expected one attached terminal after opening a tab.")
        }
        try Data().write(to: profile.appendingPathComponent("tab-go"))
        try wait(FileManager.default.fileExists(atPath: profile.appendingPathComponent("tab-finished").path), "Background shell output")
        guard row("hidden-output") == nil else { throw fail("Background terminal took a snapshot while detached.") }
        second.send("echo $$ > \"$HOME/second-pid\"; printf '%s%s\\n' second- tab\r")
        func secondOutput() -> Bool {
            second.screen?.lines.contains { $0.map(\.text).joined().trimmingCharacters(in: .whitespaces) == "second-tab" } == true
        }
        try wait(secondOutput() && second.screen?.latest?.exitcode == 0, "Independent second terminal")
        let secondTitle = window.title
        tabs.cycle(by: -1)
        try wait(row("hidden-output") != nil && view.screen?.latest?.exitcode == 0, "Restoring background output")
        guard window.firstResponder === view, second.window == nil, window.title != secondTitle else {
            throw fail("Tab switch lost responder or command title.")
        }
        tabs.cycle(by: 1)
        guard secondOutput(), window.title == secondTitle else { throw fail("Second tab lost its state or title.") }
        let pidPath = profile.appendingPathComponent("second-pid")
        guard let secondPID = Int32(try String(contentsOf: pidPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw fail("Missing second shell PID.")
        }
        tabs.closeActive()
        try wait(kill(secondPID, 0) == -1 && errno == ESRCH, "Closed tab shell termination")
        guard tabs.count == 1, tabs.active === view, window.firstResponder === view, view.frame == tabs.bounds else {
            throw fail("Closing a tab did not restore the single-terminal layout.")
        }
        view.send("exit\r")
        try wait(view.screen?.exit != nil, "Shell exit")
        print("Native window passed IME, CJK copy, paste, cursor editing, resize, command marks, scrollback, Vim, independent tabs, hidden output, tab disposal and exit checks.")
    }

    private static func fail(_ description: String) -> NSError {
        NSError(domain: "GenieTermWindowSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
