// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import Darwin

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var tabs: TerminalTabs?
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
            let window = makeWindow()
            let tabs = TerminalTabs(frame: window.contentView!.bounds)
            window.contentView = tabs
            self.window = window
            self.tabs = tabs
            for _ in 0..<count { try tabs.open(helper: helper) }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(tabs.active)
            NSApplication.shared.activate(ignoringOtherApps: true)
        } catch {
            show(error)
            if let tabs, tabs.count > 0 {
                window?.makeKeyAndOrderFront(nil)
                window?.makeFirstResponder(tabs.active)
            } else {
                NSApplication.shared.terminate(nil)
            }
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
        do { try tabs?.open(helper: helper) } catch { show(error) }
    }

    @objc private func closeTab(_ sender: Any?) {
        guard let tabs else { return }
        if tabs.count > 1 { tabs.closeActive() } else { window?.performClose(sender) }
    }

    @objc private func previousTab(_ sender: Any?) { tabs?.cycle(by: -1) }
    @objc private func nextTab(_ sender: Any?) { tabs?.cycle(by: 1) }

    private func makeWindow() -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 1050, height: 680)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "GenieTerm Native"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 260, height: 180)
        window.tabbingMode = .disallowed
        window.delegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        if !window.setFrameUsingName("GenieTermNativeWindow") { window.center() }
        window.setFrameAutosaveName("GenieTermNativeWindow")
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) { tabs?.active?.resumeDisplay() }
    func windowDidDeminiaturize(_ notification: Notification) { tabs?.active?.resumeDisplay() }
    func windowWillClose(_ notification: Notification) { tabs?.closeAll() }
    func applicationWillTerminate(_ notification: Notification) { tabs?.closeAll() }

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
        window.addItem(withTitle: "Close Tab", action: #selector(closeTab(_:)), keyEquivalent: "w").target = self
        // AppKit derives Shift from the braces when matching these menu equivalents.
        for (name, selector, key) in [("Previous Tab", #selector(previousTab(_:)), "{"),
                                      ("Next Tab", #selector(nextTab(_:)), "}")] {
            window.addItem(withTitle: name, action: selector, keyEquivalent: key).target = self
        }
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
