// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

enum Chrome {
    static let canvas = pair(0x0B0C0F, 0xE9ECF1)
    static let panel = pair(0x121215, 0xFAFAFB)
    static let raised = pair(0x1E1F23, 0xFFFFFF)
    static let hover = pair(0x2D2F35, 0xDEE4ED)
    static let line = pair(0x35373E, 0xCDD3DD)
    static let text = pair(0xECEEF3, 0x161D2B)
    static let secondary = pair(0xA2A8B4, 0x555F71)
    static let accent = pair(0x48A9FF, 0x1268BB)

    private static func pair(_ dark: Int, _ light: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            func value(_ shift: Int) -> CGFloat { CGFloat((rgb >> shift) & 255) / 255 }
            return NSColor(srgbRed: value(16), green: value(8), blue: value(0), alpha: 1)
        }
    }

    static func symbol(_ name: String, _ color: NSColor, x: CGFloat, y: CGFloat, size: CGFloat = 12) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        icon.draw(in: NSRect(x: round(x - icon.size.width / 2), y: round(y - icon.size.height / 2),
                             width: icon.size.width, height: icon.size.height))
    }

    @discardableResult
    static func label(_ value: String, _ color: NSColor, x: CGFloat, y: CGFloat, width: CGFloat,
                      size: CGFloat = 12, weight: NSFont.Weight = .medium,
                      truncation: NSLineBreakMode = .byTruncatingTail) -> CGFloat {
        guard width > 0 else { return 0 }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = truncation
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                     .foregroundColor: color, .paragraphStyle: style]
        let text = value as NSString
        let measured = text.size(withAttributes: attrs)
        text.draw(in: NSRect(x: x, y: round(y - measured.height / 2), width: width, height: measured.height),
                  withAttributes: attrs)
        return min(width, ceil(measured.width))
    }
}

// Keep AppKit button tracking and accessibility while drawing the compact controls
// shared by the title bar and pane headers.
class ChromeButton: NSButton {
    var symbol: String { didSet { if symbol != oldValue { needsDisplay = true } } }
    var invoke: (() -> Void)?
    var hot = false { didSet { needsDisplay = true } }
    private var hoverArea: NSTrackingArea?
    var symbolSize: CGFloat = 13
    var hovered: Bool {
        guard hot, let window, window.isKeyWindow else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    init(_ symbol: String, _ label: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(clickButton)
        describe(label)
    }
    required init?(coder: NSCoder) { nil }
    func describe(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
    }
    @objc private func clickButton() { invoke?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
        hot = window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }
    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            Chrome.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        Chrome.symbol(symbol, hovered ? Chrome.text : Chrome.secondary,
                      x: bounds.midX, y: bounds.midY, size: symbolSize)
    }
    func show(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height : 0), in: self)
    }
}
