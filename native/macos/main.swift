// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import Darwin

private final class TerminalWindow: NSWindow {
    var createTab: (() -> Void)?
    override func newWindowForTab(_ sender: Any?) { createTab?() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var windows = [ObjectIdentifier: (NSWindow, TerminalView)]()
    private var helper = ""
    private var terminationSignal: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A caught disposition resets to the default when a child execs; SIG_IGN would leak into every new shell.
        Darwin.signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApplication.shared.terminate(nil) }
        terminationSignal = source
        source.activate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.mainMenu = makeMenu()
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            helper = try argument("--helper", in: arguments) ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/genie").path
            guard let count = Int(try argument("--tabs", in: arguments) ?? "1"), (1...16).contains(count) else {
                throw failure("--tabs must be an integer between 1 and 16.")
            }
            var selected: NSWindow?
            for _ in 0..<count { selected = try openTab(after: selected) }
            NSApplication.shared.activate(ignoringOtherApps: true)
        } catch {
            show(error)
            if windows.isEmpty { NSApplication.shared.terminate(nil) }
        }
    }

    private func argument(_ option: String, in arguments: [String]) throws -> String? {
        guard let index = arguments.firstIndex(of: option) else { return nil }
        guard index + 1 < arguments.count else { throw failure(option + " requires a value.") }
        return arguments[index + 1]
    }

    private func failure(_ text: String) -> NSError {
        NSError(domain: "GenieTerm", code: 2, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func show(_ error: Error) {
        fputs("GenieTerm Native: " + error.localizedDescription + "\n", stderr)
        NSAlert(error: error).runModal()
    }

    @objc private func newTab(_ sender: Any?) {
        do { _ = try openTab(after: NSApplication.shared.keyWindow) } catch { show(error) }
    }

    @discardableResult
    private func openTab(after parent: NSWindow?) throws -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 1050, height: 680)
        let window = TerminalWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
        window.title = "GenieTerm Native"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 260, height: 180)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "terminal"
        window.createTab = { [weak self] in self?.newTab(nil) }
        window.delegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        if parent == nil {
            if !window.setFrameUsingName("GenieTermNativeWindow") { window.center() }
            window.setFrameAutosaveName("GenieTermNativeWindow")
        }
        let terminal = TerminalView(frame: window.contentView?.bounds ?? frame)
        terminal.autoresizingMask = [.width, .height]
        window.contentView = terminal
        try terminal.open(helper: helper)
        windows[ObjectIdentifier(window)] = (window, terminal)
        if let parent { parent.addTabbedWindow(window, ordered: .above) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(terminal)
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow { windows[ObjectIdentifier(window)]?.1.resumeDisplay() }
    }

    func windowDidDeminiaturize(_ notification: Notification) { windowDidBecomeKey(notification) }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.removeValue(forKey: ObjectIdentifier(window))?.1.close()
    }

    func applicationWillTerminate(_ notification: Notification) {
        for (_, terminal) in windows.values { terminal.close() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        let app = submenu("GenieTerm Native")
        app.addItem(withTitle: "Hide GenieTerm Native", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit GenieTerm Native", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = submenu("Edit")
        edit.addItem(withTitle: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")

        let terminal = submenu("Terminal")
        terminal.addItem(withTitle: "New Tab", action: #selector(newTab(_:)), keyEquivalent: "t").target = self
        terminal.addItem(.separator())
        terminal.addItem(withTitle: "Previous Command", action: #selector(TerminalView.previousCommand(_:)),
                         keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        terminal.addItem(withTitle: "Next Command", action: #selector(TerminalView.nextCommand(_:)),
                         keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))

        let window = submenu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApplication.shared.windowsMenu = window
        return bar
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
if FileManager.default.currentDirectoryPath == "/" {
    _ = FileManager.default.changeCurrentDirectoryPath(NSHomeDirectory())
}
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
