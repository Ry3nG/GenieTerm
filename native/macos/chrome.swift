// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

enum Chrome {
    static let canvas = pair(0x0B0C0F, 0xE7EBF1)
    static let panel = pair(0x111216, 0xFFFFFF)
    static let raised = pair(0x1A1B20, 0xF4F6FA)
    static let control = pair(0x22242B, 0xEAEFF6)
    static let hover = pair(0x2B2E38, 0xDCE3EE)
    static let pressed = pair(0x353945, 0xCDD7E6)
    static let line = pair(0x2F333E, 0xCFD6E2)
    static let subtleLine = pair(0x23262F, 0xE3E8F0)
    static let text = pair(0xF1F3F7, 0x151B26)
    static let secondary = pair(0x949BA9, 0x5A6475)
    static let accent = pair(0x3B9EFF, 0x0A68D8)

    static func isDark(_ appearance: NSAppearance? = nil) -> Bool {
        (appearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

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
    var hot = false { didSet { if oldValue != hot { needsDisplay = true } } }
    var iconTint: NSColor? { didSet { needsDisplay = true } }
    private var hoverArea: NSTrackingArea?
    private var keyObservers: [NSObjectProtocol] = []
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
    deinit { keyObservers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        guard let window else { hot = false; return }
        let center = NotificationCenter.default
        keyObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.hot = false
                    self?.needsDisplay = true
                }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.needsDisplay = true }
            }
        ]
    }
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
        hot = window.map { $0.isKeyWindow && visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }
    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            Chrome.pressed.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        } else if hovered {
            Chrome.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let color = iconTint ?? (hovered || isHighlighted ? Chrome.text : Chrome.secondary)
        Chrome.symbol(symbol, color, x: bounds.midX, y: bounds.midY, size: symbolSize)
    }
}
