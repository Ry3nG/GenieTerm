// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

@MainActor
func testToolNavigation(_ manager: WorkspaceManager, window: WorkspaceWindow, terminal: TerminalView) async throws {
    let panels = ToolPanels.shared
    let width = window.frame.width
    let start = NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.count
    func assertInline(_ title: String) throws {
        guard let surface = panels.surface(in: window), surface.current?.title == title,
              surface.current?.bodyView.window === window, !surface.isHidden, window.attachedSheet == nil,
              window.host.bounds.contains(surface.panelFrame),
              NSApp.windows.filter({ $0.isVisible && $0.canBecomeKey }).count <= start else {
            throw WaveError("Expected \(title) inside the original workspace at width \(width).")
        }
    }
    func capture(_ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_SCREENSHOTS"] else { return }
        let host = window.host
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "/" + name + ".png"))
    }
    func checkCompact(_ name: String) async throws {
        let startFrame = window.frame
        let style = window.appearance
        defer {
            window.appearance = style
            window.setFrame(startFrame, display: false)
            window.host.layoutSubtreeIfNeeded()
        }
        window.setFrame(NSRect(origin: startFrame.origin, size: NSSize(width: 386, height: 628)), display: false)
        window.host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        guard let surface = panels.surface(in: window), window.host.bounds.contains(surface.panelFrame) else {
            throw WaveError("Tool extended outside the narrow workspace.")
        }
        if name == "search" {
            for _ in 0..<40 where terminal.selectedText != "not found" {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            guard terminal.selectedText == "not found" else {
                throw WaveError("Resizing removed the current Find highlight.")
            }
        }
        try capture(name + "-compact")
        if ProcessInfo.processInfo.environment["GENIETERM_NATIVE_SCREENSHOTS"] != nil {
            window.appearance = NSAppearance(named: .aqua)
            try await Task.sleep(nanoseconds: 140_000_000)
            try capture(name + "-light")
        }
    }
    func escape() throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                          context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                          isARepeat: false, keyCode: 53) else { throw WaveError("No Escape event") }
        NSApp.sendEvent(event)
    }
    let markdown = """
    # GenieTerm 1.8

    Desktop download instructions

    ## Native on Mac

    Keep your native profile.

    - Manual updates

    ## Desktop

    - Desktop update instructions
    """
    guard let notes = NativeReleaseNotes(version: "1.8.1", markdown: markdown),
          notes.summary == "Keep your native profile.", notes.highlights == ["Manual updates"] else {
        throw WaveError("What's New should show only native release highlights.")
    }
    let noteDirectory = manager.client.dataDirectory
    let marker = noteDirectory.appendingPathComponent("native-last-version")
    try "1.8.0".write(to: marker, atomically: true, encoding: .utf8)
    notes.didLaunch(in: window, directory: noteDirectory, existingProfile: true)
    try assertInline("What's New")
    try escape()
    notes.didLaunch(in: window, directory: noteDirectory, existingProfile: true)
    guard !panels.isPresented(in: window), try String(contentsOf: marker, encoding: .utf8) == "1.8.1" else {
        throw WaveError("What's New did not remember the native upgrade.")
    }
    if let path = ProcessInfo.processInfo.environment["GENIETERM_NATIVE_APP_PATH"], path.hasSuffix(".app/Contents/Resources") {
        let url = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: url), let release = NativeReleaseNotes.bundled(in: bundle),
              !release.highlights.isEmpty else { throw WaveError("The bundle is missing its Native on Mac highlights.") }
        try FileManager.default.removeItem(at: marker)
        release.didLaunch(in: window, directory: noteDirectory, existingProfile: false)
        guard !panels.isPresented(in: window) else { throw WaveError("What's New interrupted first launch.") }
        release.show(in: window)
        try assertInline("What's New")
        try capture("whats-new")
        try escape()
    }
    terminal.send("hi\r")
    for _ in 0..<250 {
        if terminal.screen?.latest?.exitcode == 127 && terminal.screen?.atprompt == true { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    guard let failed = terminal.screen?.latest, failed.text == "hi" && failed.exitcode == 127,
          !panels.isPresented(in: window) else { throw WaveError("A command error should stay in the terminal") }
    try capture("terminal")
    let block = window.active!.focusedPane!.id
    let fullSize = terminal.frame.size
    terminal.commandAction("fix")
    if let confirmation = ProcessInfo.processInfo.environment["GENIETERM_TEST_FIX_ACK"] {
        for _ in 0..<250 {
            if FileManager.default.fileExists(atPath: confirmation) { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        guard FileManager.default.fileExists(atPath: confirmation) else {
            throw WaveError("The local AI fixture did not receive the failed command and its output.")
        }
    }
    try await Task.sleep(nanoseconds: 350_000_000)
    try assertInline("Command AI")
    if fullSize.width >= 365 && fullSize.height >= 450 {
        guard terminal.frame.width == fullSize.width, terminal.frame.height < fullSize.height,
              panels.surface(in: window)!.panelFrame.maxY <= window.host.convert(terminal.bounds, from:terminal).minY + 1 else {
            throw WaveError("Fix must leave room for the original shell.")
        }
    }
    try capture("fix")
    try await checkCompact("fix")
    // Exercise the live Shortcut → preview RPC → page → back path. A hidden
    // page must never issue a second request or run the proposed command.
    let composer = panels.surface(in:window)!.current
    let draft = "继续解释 hi"
    let selected = NSRange(location: 1, length: 2)
    guard let field = window.firstResponder as? NSTextView, field.isFieldEditor else {
        throw WaveError("Command AI did not focus its prompt.")
    }
    field.insertText(draft, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    field.setSelectedRange(selected)
    guard !window.makeFirstResponder(terminal) else { throw WaveError("A terminal took focus through an open tool.") }
    try await Task.sleep(nanoseconds: 50_000_000)
    if let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[.command,.shift],
                                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                                    context:nil,characters:"I",charactersIgnoringModifiers:"I",isARepeat:false,keyCode:34) {
        _ = window.performKeyEquivalent(with:event)
    }
    for _ in 0..<100 {
        if panels.surface(in:window)?.current?.title == "AI Context" { break }
        try await Task.sleep(nanoseconds:20_000_000)
    }
    try assertInline("AI Context")
    try escape()
    guard panels.surface(in:window)?.current === composer, terminal.screen?.latest?.exitcode == 127 else {
        throw WaveError("Review discarded the command or ran the proposal.")
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    guard let resumed = window.firstResponder as? NSTextView, resumed.string == draft, resumed.selectedRange() == selected else {
        throw WaveError("Returning from AI Context lost the draft or its selection.")
    }
    try await manager.perform("settings", in: window)
    try await Task.sleep(nanoseconds: 200_000_000)
    try assertInline("Settings")
    try capture("settings")
    let originalFrame = window.frame
    let compact = NSRect(origin: originalFrame.origin, size: NSSize(width: 380, height: 220))
    window.setFrame(compact, display:false)
    window.host.layoutSubtreeIfNeeded()
    try await Task.sleep(nanoseconds: 150_000_000)
    try assertInline("Settings")
    try capture("settings-small")
    guard let scroll = panels.surface(in:window)?.current?.scroller, scroll.hasVerticalScroller,
          (scroll.documentView?.bounds.height ?? 0) > scroll.bounds.height else {
        throw WaveError("Short windows need scrolling to reach all settings.")
    }
    window.setFrame(originalFrame, display:false)
    window.host.layoutSubtreeIfNeeded()
    try escape()
    try assertInline("Command AI")
    try escape()
    guard !panels.isPresented(in: window), window.firstResponder === terminal,
          terminal.frame.size == fullSize, window.active?.focusedPane?.id == block else { throw WaveError("Escape did not restore terminal focus.") }
    for (route,title) in [("history","Command History"),("ssh","SSH Connections"),("inspector","Command Output"), ("search","Find in Terminal")] {
        try await manager.perform(route, in: window)
        try await Task.sleep(nanoseconds: 220_000_000)
        try assertInline(title)
        if route == "search" {
            guard let page = panels.surface(in: window)?.current, let field = page.searchField(),
                  window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                throw WaveError("Find cannot receive a query.")
            }
            editor.insertText("not found", replacementRange: editor.selectedRange())
            try await Task.sleep(nanoseconds: 180_000_000)
            try await manager.perform("search", in: window)
            guard panels.surface(in: window)?.current === page, field.stringValue == "not found" else {
                throw WaveError("Repeating Find lost the search query.")
            }
        }
        try capture(route)
        try await checkCompact(route)
        manager.dispatch("close-block", in: window)
        guard !panels.isPresented(in: window), window.firstResponder === terminal else {
            throw WaveError("Command-W did not close the tool first.")
        }
    }
    if ProcessInfo.processInfo.environment["GENIETERM_NATIVE_SCREENSHOTS"] != nil {
        let startFrame = window.frame
        let startAppearance = window.appearance
        window.setFrame(NSRect(origin: startFrame.origin, size: NSSize(width: 1360, height: 840)), display: false)
        try await manager.addBlock(["view": "host", "host:tab": "ports"], in: window)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        try capture("ports-view")
        if let pane = window.active?.focusedPane {
            let ctx = ToolContext(client: manager.client, terminal: nil, block: pane.object, open: { _ in })
            var def = ForwardDefinition(port: 8799)
            def.address = "127.0.0.1"
            panels.show("Forward Port", size: NSSize(width: 400, height: 420), fitContent: true, in: pane) { close in
                ForwardEditor(ctx: ctx, host: "zrgong@gpu-5090-tailscale", initial: def, close: close)
            }
            try await Task.sleep(nanoseconds: 350_000_000)
            try capture("ports-modal")
            window.appearance = NSAppearance(named: .aqua)
            try await Task.sleep(nanoseconds: 250_000_000)
            try capture("ports-modal-light")
            panels.dismiss(in: window)
        }
        window.appearance = startAppearance
        try await manager.perform("close-block", in: window)
        window.setFrame(startFrame, display: false)
        window.host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
    }
    if let receipt = ProcessInfo.processInfo.environment["GENIETERM_TEST_FIX_ACK"] {
        let fm = FileManager.default
        let hold = receipt + ".hold", done = receipt + ".done"
        func awaitMarker(_ path: String) async throws {
            for _ in 0..<500 {
                if fm.fileExists(atPath:path) { return }
                try await Task.sleep(nanoseconds:20_000_000)
            }
            throw WaveError("Timed out waiting for the delayed Fix response.")
        }
        // The model answers only after Back, Close, or reopening Command AI.
        // Keep the old page alive to simulate a late keyboard action too.
        for round in 0..<6 {
            try fm.removeItem(atPath:receipt)
            try Data().write(to:URL(fileURLWithPath:hold))
            try await manager.perform("inspector", in:window)
            let inspector = panels.surface(in:window)?.current
            let ctx = ToolContext(client:manager.client, terminal:terminal,
                                  block:window.active!.focusedPane!.object, open:{ _ in })
            showCommandAI(ctx:ctx, mode:"fix", command:failed, captured:"zsh: command not found: hi")
            try assertInline("Command AI")
            try await awaitMarker(receipt)
            let old = panels.surface(in:window)?.current
            switch round % 3 {
            case 0:
                try escape()
                guard panels.surface(in:window)?.current === inspector else { throw WaveError("Back lost Command Output.") }
            case 1: manager.dispatch("close-block", in:window)
            default: showCommandAI(ctx:ctx, mode:"compose")
            }
            let current = panels.surface(in:window)?.current
            try fm.removeItem(atPath:hold)
            try await awaitMarker(done)
            try fm.removeItem(atPath:done)
            old?.reviewContext?()
            try await Task.sleep(nanoseconds:100_000_000)
            guard old?.bodyView.window == nil, panels.surface(in:window)?.current === current,
                  terminal.screen?.latest?.streamid == failed.streamid else {
                throw WaveError("A late Fix response changed the workspace.")
            }
            panels.dismiss(in:window)
            guard window.firstResponder === terminal else { throw WaveError("Cancelling Fix lost the shell.") }
        }
        print("Repeated Back, Close and replacement during delayed model replies passed.")
    }
    // Ignore an old async callback after replacement. Closing and reopening must
    // not retain a previous surface or its NSEvent monitor.
    for _ in 0..<12 {
        var stale: (() -> Void)?
        panels.show("Search", in: terminal) { close in stale = close; return Text("old") }
        let old = panels.surface(in: window)
        panels.show("Search", in: terminal) { _ in Text("new") }
        stale?()
        guard panels.surface(in: window)?.depth == 1 else { throw WaveError("Stale tool dismissed new page.") }
        try escape()
        if old?.window != nil || window.firstResponder !== terminal { throw WaveError("Tool did not detach.") }
    }
    print("Inline Fix, Settings, History, SSH, Command Output, keyboard dismissal and focus passed.")
}
