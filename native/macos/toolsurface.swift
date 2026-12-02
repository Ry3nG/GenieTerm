// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

// Each workspace owns its navigation. The surface exists only while a tool
// is open. No additional key windows, global retained pages or idle monitors.
@MainActor
final class ToolPanels {
    static let shared = ToolPanels()

    func surface(in window: NSWindow) -> ToolSurface? {
        window.contentView?.subviews.compactMap { $0 as? ToolSurface }.first
    }

    func isPresented(in window: NSWindow) -> Bool { surface(in: window) != nil }

    @discardableResult
    func dismiss(in window: NSWindow) -> Bool {
        guard let surface = surface(in: window) else { return false }
        surface.finish()
        return true
    }

    func show<Content: View>(_ title: String, size: NSSize = NSSize(width: 620, height: 460),
                             in anchor: NSView? = nil, _ content: (@escaping () -> Void) -> Content) {
        // Never route an async action from a destroyed pane to the current window.
        guard anchor == nil || anchor?.window != nil,
              let owner = anchor?.window ?? NSApp.keyWindow ?? NSApp.mainWindow,
              let root = owner.contentView else { return }
        let stack: ToolSurface
        if let current = surface(in: owner) {
            stack = current
        } else {
            stack = ToolSurface(frame: root.bounds)
            stack.returnFocus = anchor as? TerminalView ?? owner.firstResponder as? NSView
            root.addSubview(stack, positioned: .above, relativeTo: nil)
        }
        let page = ToolPage(title, size: size, anchor: anchor)
        let hosted = NSHostingView(rootView: content { [weak stack, weak page] in
            guard let stack, let page, stack.current === page else { return }
            stack.finish()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .tint(Color(nsColor: Chrome.accent)))
        if #available(macOS 13, *) { hosted.sizingOptions = [] }
        page.bodyView = hosted
        stack.push(page)
    }
}

@MainActor
final class ToolPage {
    let title: String
    let size: NSSize
    weak var anchor: NSView?
    var lowerFind = false
    var isDock: Bool { ["Command AI", "AI Context", "Command Output"].contains(title) }
    var reviewContext: (() -> Void)?
    var onReveal: (() -> Void)?
    weak var focus: NSView?
    var bodyView: NSView!

    init(_ title: String, size: NSSize, anchor: NSView?) {
        self.title = title
        self.size = size
        self.anchor = anchor
    }

    func bounds(in workspace: NSRect, terminal: NSRect?) -> NSRect {
        let paneLocal = ["Command AI", "AI Context", "Find in Terminal", "Command Output"].contains(title)
        var frame = workspace
        if paneLocal, let terminal, terminal.width >= 365, terminal.height >= 310 {
            frame = terminal.intersection(workspace)
        }
        if isDock {
            return NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(310, frame.height)).integral
        }
        if title == "Settings" { return frame.integral }
        if ["Workspaces", "All Tabs", "Contents"].contains(title) {
            return NSRect(x: frame.minX, y: frame.minY, width: min(430, frame.width), height: frame.height).integral
        }
        if ["Command History", "Durable Sessions", "SSH Connections", "Transfers",
            "Tools", "Block Actions", "File Actions"].contains(title) {
            let w = min(title == "Tools" ? 430 : size.width, frame.width)
            return NSRect(x: frame.maxX - w, y: frame.minY, width: w, height: frame.height).integral
        }
        frame = frame.insetBy(dx: 8, dy: 8)
        if frame.isEmpty { return .zero }
        let w = min(size.width, frame.width)
        let h = min(size.height, frame.height)
        let x = frame.midX - w / 2
        switch title {
        case "Find in Terminal":
            return NSRect(x: frame.maxX - w, y: lowerFind ? frame.minY : frame.maxY - h, width: w, height: h).integral
        default:
            return NSRect(x: x, y: frame.maxY - h - min(28, (frame.height-h)/2), width: w, height: h).integral
        }
    }
}

@MainActor
final class ToolSurface: NSView {
    weak var returnFocus: NSView?
    private weak var dock: BlockPane?
    private var pages = [ToolPage]()
    private var monitor: Any?
    private let card = NSView()
    private let caption = NSTextField(labelWithString: "")
    private let back = ChromeButton("chevron.left", "Back (Esc)")
    private let close = ChromeButton("xmark", "Close and return to workspace")
    private let separator = NSView()
    var current: ToolPage? { pages.last }
    var depth: Int { pages.count }
    var panelFrame: NSRect { card.frame }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityRole(.group)
        card.wantsLayer = true
        card.layer?.cornerRadius = 11
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
        caption.textColor = Chrome.text
        caption.lineBreakMode = .byTruncatingTail
        back.invoke = { [weak self] in self?.goBack() }
        close.invoke = { [weak self] in self?.finish() }
        addSubview(card)
        separator.wantsLayer = true
        for control in [back, caption, close, separator] as [NSView] { card.addSubview(control) }
        refreshColors()
    }
    required init?(coder: NSCoder) { nil }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = Chrome.raised.cgColor
            card.layer?.borderColor = Chrome.line.cgColor
            separator.layer?.backgroundColor = Chrome.line.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshColors() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.window === self.window, let owner = self.window,
                  owner.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            // Escape first cancels an unfinished composition (e.g. Chinese IME).
            if (owner.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return event }
            if event.keyCode == 53 || (event.modifierFlags.intersection([.command,.option,.shift,.control]) == .command && event.charactersIgnoringModifiers == "[") {
                self.goBack()
                return nil
            }
            return event
        }
    }

    func push(_ page: ToolPage) {
        if let current, let editor = window?.firstResponder as? NSView {
            current.focus = (editor as? NSTextView)?.delegate as? NSView ?? editor
        }
        _ = window?.makeFirstResponder(self)
        // Reopening a route cannot grow the stack or leave stale Close callbacks.
        if let prior = pages.firstIndex(where: { $0.title == page.title && $0.anchor === page.anchor }) {
            while pages.count > prior { pages.removeLast().bodyView.removeFromSuperview() }
        }
        current?.bodyView.isHidden = true
        pages.append(page)
        card.addSubview(page.bodyView)
        reveal()
    }

    // Preserve terminal columns and leave room for live output. Small splits
    // use the workspace itself when there isn't space to show both regions.
    func dockHeight(for body: NSView, size: NSSize) -> CGFloat {
        guard size.width >= 365, size.height >= 450,
              current?.isDock == true, current?.anchor === body else { return 0 }
        return 310
    }

    private func updateDock(_ target: BlockPane?) {
        guard dock !== target else { return }
        let previous = dock
        dock = target
        for pane in [previous, target].compactMap({ $0 }) {
            pane.needsLayout = true
            pane.layoutSubtreeIfNeeded()
        }
    }

    private func reveal() {
        guard let current else { return }
        updateDock(current.isDock ? (current.anchor?.superview as? BlockPane) : nil)
        card.layer?.cornerRadius = current.isDock ? 6 : 10
        current.bodyView.isHidden = false
        current.onReveal?()
        caption.stringValue = current.title
        setAccessibilityLabel(current.title)
        back.isHidden = pages.count == 1
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let view = current.focus, view.window === window, view.isDescendant(of: current.bodyView) {
            _ = window?.makeFirstResponder(view)
        }
    }

    func goBack() {
        guard pages.count > 1 else { finish(); return }
        _ = window?.makeFirstResponder(self)
        pages.removeLast().bodyView.removeFromSuperview()
        reveal()
    }

    func finish() {
        let owner = window
        _ = owner?.makeFirstResponder(nil)
        removeFromSuperview()
        updateDock(nil)
        if let target = returnFocus, target.window === owner, !target.isHiddenOrHasHiddenAncestor {
            _ = owner?.makeFirstResponder(target)
        }
    }

    override func cancelOperation(_ sender: Any?) { goBack() }
    // Tab switching and the title bar remain directly usable during navigation.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let workspace = superview as? WorkspaceHost, !workspace.toolFrame.contains(point) { return nil }
        return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { finish() }
    }

    override func scrollWheel(with event: NSEvent) {
        if let anchor = current?.anchor as? TerminalView, anchor.window === window,
           anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)),
           !card.frame.contains(convert(event.locationInWindow, from: nil)) {
            anchor.scrollWheel(with: event)
        } else { super.scrollWheel(with: event) }
    }

    override func layout() {
        super.layout()
        guard let page = current else { return }
        let area = (superview as? WorkspaceHost)?.toolFrame ?? bounds
        var rect = page.anchor.flatMap { $0.window === window ? convert($0.bounds, from: $0) : nil }
        if let dock, dock.commandDockHeight > 0 {
            rect?.origin.y -= dock.commandDockHeight
            rect?.size.height += dock.commandDockHeight
        }
        let frame = page.bounds(in: area, terminal: rect)
        card.frame = frame
        let w = frame.width, h = frame.height
        let left: CGFloat = back.isHidden ? 14 : 40
        back.frame = NSRect(x: 6, y: h-30, width: 28, height: 26)
        caption.frame = NSRect(x: left, y: h-26, width: max(0, w-left-46), height: 18)
        close.frame = NSRect(x: w-34, y: h-30, width: 28, height: 26)
        separator.frame = NSRect(x: 0, y: h-35, width: w, height: 1)
        page.bodyView.frame = NSRect(x: 14, y: 14, width: max(0, w-28), height: max(0,h-63))
    }
}
