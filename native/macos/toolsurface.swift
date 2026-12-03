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

    func relayout(in window: NSWindow?) {
        guard let window, let surface = surface(in: window) else { return }
        surface.needsLayout = true
    }

    func show<Content: View>(_ title: String, size: NSSize = NSSize(width: 620, height: 460),
                             fitContent: Bool = false,
                             in anchor: NSView? = nil, _ content: (@escaping () -> Void) -> Content) {
        let page = ToolPage(title, size: size, anchor: anchor)
        page.fitContent = fitContent
        show(page, content)
    }

    func show<Content: View>(_ page: ToolPage, _ content: (@escaping () -> Void) -> Content) {
        let anchor = page.anchor, title = page.title
        // Never route an async action from a destroyed pane to the current window.
        guard anchor == nil || anchor?.window != nil,
              let owner = anchor?.window ?? NSApp.keyWindow ?? NSApp.mainWindow,
              let root = owner.contentView else { return }
        let stack: ToolSurface
        if let current = surface(in: owner) {
            stack = current
        } else {
            stack = ToolSurface(frame: root.bounds)
            stack.returnFocus = (anchor as? BlockPane)?.terminal
                ?? (anchor as? TerminalView)
                ?? ToolPage.control(for: owner.firstResponder)
            root.addSubview(stack, positioned: .above, relativeTo: nil)
        }
        // Repeating Find or the palette shortcut should select the current
        // query, not erase it or create a second copy of the same tool.
        if let existing = stack.current, existing.title == title, existing.anchor === anchor,
           ["Find in Terminal", "Command Palette", "Command History"].contains(title),
           let search = existing.searchField() {
            search.selectText(nil)
            return
        }
        let wrapped = content { [weak stack, weak page] in
            guard let stack, let page, stack.current === page else { return }
            stack.finish()
        }
        let rootView: AnyView = page.fitContent
            ? AnyView(wrapped.frame(maxWidth: .infinity).tint(Color(nsColor: Chrome.accent)))
            : AnyView(wrapped.frame(maxWidth: .infinity, maxHeight: .infinity).tint(Color(nsColor: Chrome.accent)))
        let hosted = NSHostingView(rootView: rootView)
        if #available(macOS 13, *) { hosted.sizingOptions = page.fitContent ? [.intrinsicContentSize] : [] }
        page.bodyView = hosted
        stack.push(page)
    }
}

@MainActor
final class ToolPage {
    let title: String
    let size: NSSize
    weak var anchor: NSView?
    var fitContent = false
    var lowerFind = false
    var isDock: Bool { ["Command AI", "AI Context", "Command Output"].contains(title) }
    var reviewContext: (() -> Void)?
    var onReveal: (() -> Void)?
    var onClose: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onReflow: (() -> Void)?
    private var reflow: Task<Void, Never>?

    // SwiftUI can deliver onDisappear after a replacement page is already live.
    // Cancel work synchronously before releasing the old hosting view.
    func detach() {
        reflow?.cancel()
        onClose?()
        onClose = nil
        content.removeFromSuperview()
    }

    func gridChanged() {
        guard onReflow != nil else { return }
        reflow?.cancel()
        reflow = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled, let self, self.bodyView.window != nil,
                  !self.bodyView.isHiddenOrHasHiddenAncestor else { return }
            self.onReflow?()
        }
    }
    weak var focus: NSView?
    private var selection: NSRange?
    var bodyView: NSView!
    private(set) var scroller: NSScrollView?
    var content: NSView { scroller ?? bodyView }

    // NSTextFields borrow one shared field editor from the window. Saving
    // that editor instead of its control can return focus to a different field.
    static func control(for responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return responder as? NSView
    }

    func searchField() -> NSSearchField? {
        func find(_ view: NSView) -> NSSearchField? {
            if view.isHidden { return nil }
            if let field = view as? NSSearchField, field.isEnabled { return field }
            for child in view.subviews {
                if let field = find(child) { return field }
            }
            return nil
        }
        return find(bodyView)
    }

    func saveFocus(in window: NSWindow?) {
        guard let control = Self.control(for: window?.firstResponder),
              control.isDescendant(of: bodyView) else { return }
        focus = control
        selection = (window?.firstResponder as? NSTextView)?.selectedRange()
    }

    func restoreFocus(in window: NSWindow?) {
        guard let window, let focus, focus.window === window, !focus.isHiddenOrHasHiddenAncestor,
              focus.isDescendant(of: bodyView), window.makeFirstResponder(focus) else { return }
        if let editor = window.firstResponder as? NSTextView, let selection,
           NSMaxRange(selection) <= editor.string.utf16.count {
            editor.setSelectedRange(selection)
        }
    }

    // Keep the header stationary and every action reachable even at the
    // smallest supported window size. Only tiny windows need an outer scroll.
    func fit(in viewport: NSRect) {
        let targetHeight = fitContent ? max(0, ceil(bodyView.fittingSize.height)) : max(0, size.height - 63)
        let minimum = min(247, targetHeight)
        if viewport.height < minimum, scroller == nil, let parent = bodyView.superview {
            saveFocus(in: parent.window)
            let scroll = NSScrollView(frame: viewport)
            scroll.drawsBackground = false
            scroll.scrollerStyle = .legacy
            scroll.hasVerticalScroller = true
            scroll.verticalScroller?.controlSize = .small
            scroll.automaticallyAdjustsContentInsets = false
            parent.addSubview(scroll)
            scroller = scroll
            scroll.documentView = bodyView
            bodyView.frame = NSRect(x: 0, y: 0, width: viewport.width, height: minimum)
            bodyView.scroll(NSPoint(x: 0, y: bodyView.isFlipped ? 0 : minimum - viewport.height))
            restoreFocus(in: parent.window)
        }
        if let scroll = scroller {
            scroll.frame = viewport
            scroll.hasVerticalScroller = viewport.height < minimum
            bodyView.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(minimum, viewport.height))
        } else {
            bodyView.frame = viewport
        }
    }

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
        var desiredHeight = size.height
        if fitContent, let body = bodyView {
            body.frame.size.width = max(1, w - 28)
            let measured = ceil(body.fittingSize.height)
            if measured > 0 {
                let cap = size.height > 0 ? size.height : frame.height
                desiredHeight = min(cap, measured + 64)
            }
        }
        let h = min(desiredHeight, frame.height)
        let x = frame.midX - w / 2
        switch title {
        case "Find in Terminal":
            return NSRect(x: frame.maxX - w, y: lowerFind ? frame.minY : frame.maxY - h, width: w, height: h).integral
        default:
            return NSRect(x: x, y: frame.maxY - h - min(42, max(0, (frame.height - h) / 2.6)), width: w, height: h).integral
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
    private let clip = NSView()
    private let caption = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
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
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = false
        card.shadow = NSShadow()
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowRadius = 24
        card.layer?.shadowOffset = CGSize(width: 0, height: -10)
        clip.wantsLayer = true
        clip.layer?.cornerRadius = 11
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 1
        card.addSubview(clip)
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
        caption.textColor = Chrome.text
        caption.lineBreakMode = .byTruncatingTail
        hint.font = .systemFont(ofSize: 10.5, weight: .medium)
        hint.textColor = Chrome.secondary
        hint.alignment = .right
        hint.setAccessibilityElement(false)
        close.symbolSize = 11
        back.symbolSize = 11
        close.describe("Close and return to workspace (⌘W)")
        back.invoke = { [weak self] in self?.goBack() }
        close.invoke = { [weak self] in self?.finish() }
        addSubview(card)
        separator.wantsLayer = true
        for control in [back, caption, hint, close, separator] as [NSView] { clip.addSubview(control) }
        refreshColors()
    }
    required init?(coder: NSCoder) { nil }

    private func refreshColors() {
        let dark = Chrome.isDark(effectiveAppearance)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            clip.layer?.backgroundColor = Chrome.raised.cgColor
            clip.layer?.borderColor = Chrome.line.cgColor
            separator.layer?.backgroundColor = Chrome.subtleLine.cgColor
            card.layer?.shadowOpacity = (current?.isDock == true || current?.title == "Settings") ? 0 : (dark ? 0.50 : 0.18)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.window === self.window, let owner = self.window,
                  owner.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            // Escape first cancels an unfinished composition (e.g. Chinese IME).
            if (owner.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return event }
            if event.keyCode == 53 {
                if !event.isARepeat { self.cancelOperation(nil) }
                return nil
            }
            if event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command && event.charactersIgnoringModifiers == "[" {
                self.goBack()
                return nil
            }
            return event
        }
    }

    func push(_ page: ToolPage) {
        let initial = pages.isEmpty
        current?.saveFocus(in: window)
        _ = window?.makeFirstResponder(self)
        // Reopening a route cannot grow the stack or leave stale Close callbacks.
        if let prior = pages.firstIndex(where: { $0.title == page.title && $0.anchor === page.anchor }) {
            while pages.count > prior { pages.removeLast().detach() }
        }
        current?.content.isHidden = true
        pages.append(page)
        clip.addSubview(page.bodyView)
        reveal(animate: initial)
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

    private func reveal(animate: Bool = false) {
        guard let current else { return }
        updateDock(current.isDock ? (current.anchor?.superview as? BlockPane) : nil)
        let radius: CGFloat = current.isDock ? 8 : (current.title == "Settings" ? 0 : 12)
        card.layer?.cornerRadius = radius
        clip.layer?.cornerRadius = radius
        clip.layer?.borderWidth = current.title == "Settings" ? 0 : 1
        refreshColors()
        current.content.isHidden = false
        current.onReveal?()
        caption.stringValue = current.title
        setAccessibilityLabel(current.title)
        back.isHidden = pages.count == 1
        if pages.count > 1 {
            back.describe("Back to " + pages[pages.count - 2].title + " (⌘[)")
        }
        hint.stringValue = back.isHidden ? "" : "⌘[  Back"
        needsDisplay = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        if animate, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = card.layer {
            animateEntrance(for: current, layer: layer)
        }
        current.restoreFocus(in: window)
    }

    private func animateEntrance(for page: ToolPage, layer: CALayer) {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        let duration: CFTimeInterval = 0.16
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0)
        fade.toValue = Float(1)
        fade.duration = duration
        fade.timingFunction = timing
        layer.add(fade, forKey: "gt.entrance.opacity")

        let motion = CABasicAnimation(keyPath: "transform")
        motion.duration = duration
        motion.timingFunction = timing
        let rightDrawer = ["Command History", "Durable Sessions", "SSH Connections", "Transfers",
                           "Tools", "Block Actions", "File Actions"].contains(page.title)
        let leftDrawer = ["Workspaces", "All Tabs", "Contents"].contains(page.title)
        if rightDrawer {
            motion.fromValue = CATransform3DMakeTranslation(20, 0, 0)
        } else if leftDrawer {
            motion.fromValue = CATransform3DMakeTranslation(-20, 0, 0)
        } else if page.isDock {
            motion.fromValue = CATransform3DMakeTranslation(0, -16, 0)
        } else if page.title != "Settings" {
            let cx = layer.bounds.midX
            let cy = layer.bounds.midY
            var t = CATransform3DMakeTranslation(cx, cy, 0)
            t = CATransform3DScale(t, 0.97, 0.97, 1)
            t = CATransform3DTranslate(t, -cx, -cy, 0)
            motion.fromValue = t
        } else {
            return
        }
        motion.toValue = CATransform3DIdentity
        layer.add(motion, forKey: "gt.entrance.transform")
    }

    func goBack() {
        guard pages.count > 1 else { finish(); return }
        _ = window?.makeFirstResponder(self)
        pages.removeLast().detach()
        reveal()
    }

    func finish() {
        let owner = window
        _ = owner?.makeFirstResponder(nil)
        while let page = pages.popLast() { page.detach() }
        removeFromSuperview()
        updateDock(nil)
        if let target = returnFocus, target.window === owner, !target.isHiddenOrHasHiddenAncestor {
            if let pane = target as? BlockPane { pane.focus() }
            else { _ = owner?.makeFirstResponder(target) }
        } else if let workspace = owner as? WorkspaceWindow {
            workspace.active?.focusedPane?.focus()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if current?.onEscape?() != true { goBack() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let current, !current.isDock, current.title != "Find in Terminal", current.title != "Settings" else { return }
        // Subtle darkening scrim in both Dark and Light Mode so cards stay crisp.
        let alpha: CGFloat = Chrome.isDark(effectiveAppearance) ? 0.44 : 0.16
        NSColor.black.withAlphaComponent(alpha).setFill()
        dirtyRect.intersection((superview as? WorkspaceHost)?.toolFrame ?? bounds).fill()
    }

    // Tab switching and the title bar remain directly usable during navigation.
    // Find in Terminal stays floating without blocking terminal selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let workspace = superview as? WorkspaceHost, !workspace.toolFrame.contains(point) { return nil }
        if current?.title == "Find in Terminal", !card.frame.contains(point) { return nil }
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
        clip.frame = NSRect(origin: .zero, size: frame.size)
        let w = frame.width, h = frame.height
        let left: CGFloat = back.isHidden ? 14 : 40
        back.frame = NSRect(x: 6, y: h - 31, width: 26, height: 26)
        hint.isHidden = w < 340 || hint.stringValue.isEmpty
        hint.frame = NSRect(x: w - 108, y: h - 25, width: 68, height: 14)
        let trailing: CGFloat = hint.isHidden ? 44 : 116
        caption.frame = NSRect(x: left, y: h - 27, width: max(0, w - left - trailing), height: 18)
        close.frame = NSRect(x: w - 33, y: h - 31, width: 26, height: 26)
        separator.frame = NSRect(x: 1, y: h - 36, width: max(0, w - 2), height: 1)
        page.fit(in: NSRect(x: 14, y: 14, width: max(0, w - 28), height: max(0, h - 64)))
    }
}
