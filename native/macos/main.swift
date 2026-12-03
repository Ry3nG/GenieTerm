// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var manager: WorkspaceManager?
    private var launch: Task<Void, Never>?
    private var scratch: URL?
    private var signalQuit = false
    private var quitting = false
    private var terminationSignal: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A caught disposition resets to the default when a child execs; SIG_IGN would leak into every new shell.
        Darwin.signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            self.signalQuit = true
            self.requestQuit()
        }
        terminationSignal = source
        source.activate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        launch = Task {
            do {
                let count = try launchTabCount()
                let client = WaveClient()
                let existingProfile = FileManager.default.fileExists(atPath: client.dataDirectory.appendingPathComponent("db/waveterm.db").path)
                let welcome = WaveImport.welcome(for: client)
                defer { welcome?.close() }
                if let welcome {
                    welcome.show { [weak self] in self?.launch?.cancel() }
                    try await welcome.decide()
                }
                try Task.checkCancellation()
                let workspace = WorkspaceManager(client: client)
                manager = workspace
                CommandNotifications.shared.manager = workspace
                installTools(client: client)
                try await client.start()
                try Task.checkCancellation()
                try await workspace.start(tabCount: count)
                try Task.checkCancellation()
                NSApp.activate(ignoringOtherApps: true)
                if let window = workspace.current, let notes = NativeReleaseNotes.bundled() {
                    notes.didLaunch(in: window, directory: client.dataDirectory, existingProfile: existingProfile)
                }
                NativeUpdater.shared.start(workspace)
            } catch is CancellationError {
                requestQuit()
            } catch {
                guard !quitting else { return }
                if Task.isCancelled { requestQuit(); return }
                fputs("GenieTerm: " + error.localizedDescription + "\n", stderr)
                NSAlert(error: error).runModal()
                requestQuit()
            }
        }
    }

    private func launchTabCount() throws -> Int {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--tabs") else { return 1 }
        guard arguments.indices.contains(index + 1), let count = Int(arguments[index + 1]), (1...16).contains(count) else {
            throw WorkspaceManager.failure("--tabs requires a number from 1 to 16.")
        }
        if ProcessInfo.processInfo.environment["GENIETERM_NATIVE_HOME"] == nil {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("genieterm-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            setenv("GENIETERM_NATIVE_HOME", temp.path, 1)
            scratch = temp
        }
        return count
    }

    // AppKit spins a modal loop for terminateLater. Enter it outside the main
    // dispatch queue so the async workspace flush can still run on that queue.
    private func requestQuit() {
        if !quitting { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        requestQuit()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        let checkActivity = !signalQuit
        signalQuit = false
        guard manager?.confirmQuitActivity(checkActivity: checkActivity) != false else { return .terminateCancel }
        quitting = true
        Task {
            let review = CloseReview()
            defer { review.finish() }
            if await manager?.canClose(review) == false {
                quitting = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            launch?.cancel()
            await launch?.value
            await manager?.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        NativeHistory.shared.flush()
        manager?.client.stop()
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.representedObject as? String == "completion" {
            // Only intercept Ctrl+Space when at a shell prompt with command composer enabled
            // so Emacs, tmux, Neovim, and running TUIs receive Ctrl+Space directly.
            guard let terminal = NSApp.keyWindow?.firstResponder as? TerminalView,
                  let screen = terminal.screen,
                  screen.atprompt, !screen.altscreen, screen.exit == nil,
                  terminal.suggestions?.enabled == true else { return false }
        }
        return true
    }

    @objc private func invoke(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        if name == "updates" {
            if let window = manager?.current { NativeUpdater.shared.show(in: window.host) }
            return
        }
        if name == "close-block", let panel = NSApp.keyWindow, !(panel is WorkspaceWindow) {
            panel.performClose(item)
            return
        }
        manager?.dispatch(name, value: item.tag == 0 ? "" : String(item.tag))
    }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        @discardableResult
        func command(_ menu: NSMenu, _ title: String, _ name: String, _ key: String = "",
                     _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: #selector(invoke(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.representedObject = name
            item.target = self
            return item
        }
        let app = submenu("GenieTerm")
        app.addItem(withTitle: "About GenieTerm", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        command(app, "Check for Updates…", "updates")
        app.addItem(.separator())
        command(app, "Settings…", "settings", ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide GenieTerm", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit GenieTerm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File")
        command(file, "New Terminal", "terminal", "n")
        command(file, "New Window", "new-window", "N")
        command(file, "New Tab", "new-tab", "t")
        command(file, "New Workspace…", "new-workspace")
        file.addItem(.separator())
        command(file, "Files", "files", "o")
        command(file, "Editor", "editor")
        command(file, "Browser", "browser")
        command(file, "Host", "host")
        file.addItem(withTitle: "Save", action: NSSelectorFromString("saveDocument:"), keyEquivalent: "s")
        file.addItem(.separator())
        command(file, "Close Block", "close-block", "w")
        command(file, "Close Tab", "close-tab", "W")

        let edit = submenu("Edit")
        for (name, selector, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                      ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        command(edit, "Find…", "search", "f")
        command(edit, "Command Palette…", "palette", "P")

        let layout = submenu("Layout")
        command(layout, "Split Right", "split-right", "d")
        command(layout, "Split Down", "split-down", "D")
        command(layout, "Zoom Block", "zoom", "m")
        command(layout, "Toggle Multi-input", "multi-input", "i", [.control, .shift])
        command(layout, "Show or Hide Tab Bar", "toggle-bar", "B")
        command(layout, "Focus Block", "focus", "i")
        for (arrow, direction) in [(NSLeftArrowFunctionKey, "left"), (NSRightArrowFunctionKey, "right"),
                                   (NSUpArrowFunctionKey, "up"), (NSDownArrowFunctionKey, "down")] {
            command(layout, "Focus " + direction.capitalized, "focus-" + direction, String(UnicodeScalar(arrow)!), [.control, .shift])
        }
        layout.addItem(.separator())
        command(layout, "Rename Tab…", "rename-tab")
        command(layout, "Move Tab Left", "tab-earlier")
        command(layout, "Move Tab Right", "tab-later")
        command(layout, "Rename Workspace…", "rename-workspace")
        command(layout, "Move Workspace Earlier", "workspace-earlier")
        command(layout, "Move Workspace Later", "workspace-later")
        command(layout, "Delete Workspace…", "delete-workspace")

        let terminal = submenu("Terminal")
        command(terminal, "Connect to SSH…", "ssh", "g")
        command(terminal, "Reconnect Terminal", "reconnect", "R")
        command(terminal, "Durable Sessions…", "sessions")
        command(terminal, "Command AI…", "ai", " ", [.command, .shift])
        command(terminal, "Explain Command with AI…", "explain")
        command(terminal, "Fix Command with AI…", "fix")
        command(terminal, "Complete Command", "completion", " ", .control)
        command(terminal, "Command History…", "history")
        command(terminal, "Inspect Output…", "inspector")
        command(terminal, "Clear Terminal", "clear-terminal", "k")
        terminal.addItem(.separator())
        command(terminal, "Previous Command", "previous-command", String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .shift])
        command(terminal, "Next Command", "next-command", String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .shift])
        command(terminal, "Show Latest Output", "live-output", String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .shift])
        command(terminal, "Larger Text", "font-up", "=")
        command(terminal, "Smaller Text", "font-down", "-")
        command(terminal, "Reset Text Size", "font-reset", "0")

        let window = submenu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "")
        // AppKit derives Shift from the braces when matching these menu equivalents.
        command(window, "Previous Tab", "previous-tab", "{")
        command(window, "Next Tab", "next-tab", "}")
        for i in 1...9 { command(window, "Select Tab " + String(i), "tab-number", String(i)).tag = i }
        NSApp.windowsMenu = window
        let help = submenu("Help")
        command(help, "Quick Start", "help", "?")
        command(help, "Feature Tour", "tour")
        command(help, "What's New", "whatsnew")
        NSApp.helpMenu = help
        return bar
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
if FileManager.default.currentDirectoryPath == "/" {
    _ = FileManager.default.changeCurrentDirectoryPath(NSHomeDirectory())
}
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
