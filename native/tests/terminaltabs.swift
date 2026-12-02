// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

final class TerminalTabs: NSView {
    private struct Tab {
        let number: Int
        let terminal: TerminalView
        var label: String { "\(number)  " + terminal.tabTitle }
    }

    private var tabs: [Tab] = []
    private var selected = -1
    private var nextNumber = 1
    private let segments = NSSegmentedControl()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    var active: TerminalView? { tabs.indices.contains(selected) ? tabs[selected].terminal : nil }
    var count: Int { tabs.count }

    override init(frame: NSRect) {
        super.init(frame: frame)
        segments.segmentStyle = .rounded
        segments.segmentDistribution = .fillEqually
        segments.trackingMode = .selectOne
        segments.target = self
        segments.action = #selector(selectSegment(_:))
        segments.setAccessibilityLabel("Terminal tabs")
        picker.target = self
        picker.action = #selector(selectFromMenu(_:))
        picker.setAccessibilityLabel("Terminal tabs")
        segments.isHidden = true
        picker.isHidden = true
        addSubview(segments)
        addSubview(picker)
    }

    required init?(coder: NSCoder) { nil }

    private var terminalFrame: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - (count > 1 ? 32 : 0)))
    }

    override func layout() {
        super.layout()
        let area = terminalFrame
        let bar = NSRect(x: 8, y: area.maxY + 3, width: max(0, bounds.width - 16), height: 26)
        let wide = CGFloat(count) * 100 <= bar.width
        segments.isHidden = count < 2 || !wide
        picker.isHidden = count < 2 || wide
        segments.frame = bar
        picker.frame = bar
        for tab in tabs where tab.terminal.frame != area { tab.terminal.frame = area }
    }

    @discardableResult
    func open(helper: String, clipboard: NSPasteboard = .general) throws -> TerminalView {
        let terminal = TerminalView(frame: terminalFrame, clipboard: clipboard)
        try terminal.open(helper: helper)
        tabs.append(Tab(number: nextNumber, terminal: terminal))
        nextNumber += 1
        terminal.titleChanged = { [weak self] in self?.updateLabels() }
        select(tabs.count - 1)
        return terminal
    }

    func select(_ index: Int) {
        guard tabs.indices.contains(index), index != selected else { return }
        if let current = active {
            if current.hasMarkedText() {
                current.inputContext?.discardMarkedText()
                current.unmarkText()
            }
            current.removeFromSuperview()
        }
        selected = index
        let terminal = tabs[index].terminal
        terminal.frame = terminalFrame
        addSubview(terminal, positioned: .below, relativeTo: segments)
        updateLabels()
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(terminal)
        terminal.resumeDisplay()
        terminal.needsDisplay = true
    }

    func cycle(by step: Int) {
        guard count > 1 else { return }
        select((selected + step + count) % count)
    }

    func closeActive() {
        guard let current = active else { return }
        let index = selected
        selected = -1
        current.removeFromSuperview()
        tabs.remove(at: index)
        current.close()
        if !tabs.isEmpty { select(min(index, count - 1)) }
    }

    func closeAll() {
        active?.removeFromSuperview()
        selected = -1
        for tab in tabs { tab.terminal.close() }
        tabs.removeAll()
    }

    private func updateLabels() {
        segments.segmentCount = count
        picker.removeAllItems()
        for (index, tab) in tabs.enumerated() {
            segments.setLabel(tab.label, forSegment: index)
            segments.setToolTip(tab.label, forSegment: index)
            picker.addItem(withTitle: tab.label)
        }
        segments.selectedSegment = selected
        picker.selectItem(at: selected)
    }

    @objc private func selectSegment(_ sender: NSSegmentedControl) { select(sender.selectedSegment) }
    @objc private func selectFromMenu(_ sender: NSPopUpButton) { select(sender.indexOfSelectedItem) }
}
