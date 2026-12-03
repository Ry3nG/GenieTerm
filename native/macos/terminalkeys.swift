// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

enum TerminalKeys {
    private static let shiftedPunctuation: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    private static func baseScalar(for event: NSEvent, raw: String, shift: Bool) -> UnicodeScalar? {
        let source: String
        if shift, let unshifted = event.characters(byApplyingModifiers: []), !unshifted.isEmpty {
            source = unshifted
        } else if shift, raw.count == 1, let ch = raw.first, let mapped = shiftedPunctuation[ch] {
            source = String(mapped)
        } else {
            source = raw
        }
        let lower = source.lowercased()
        guard lower.unicodeScalars.count == 1, let scalar = lower.unicodeScalars.first,
              scalar.value >= 32, scalar.value != 127, !(0xF700...0xF8FF).contains(scalar.value) else {
            return nil
        }
        return scalar
    }

    // Supports standard xterm/VT sequences plus Kitty Keyboard Protocol (CSI u)
    // when requested by the running application (Neovim, Helix, Fish, Claude Code, etc.).
    static func sequence(for event: NSEvent, appCursor: Bool, kittyFlags: UInt8 = 0, optionIsMeta: Bool = false) -> String? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.contains(.command) else { return nil }
        let shift = flags.contains(.shift), alt = flags.contains(.option), ctrl = flags.contains(.control)
        let modifier = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0)
        let esc = "\u{1b}"
        let disambiguate = (kittyFlags & 1) != 0
        let reportAll = (kittyFlags & 8) != 0
        let reportText = (kittyFlags & 16) != 0

        let keys: [UInt16: String] = [123: "D", 124: "C", 125: "B", 126: "A", 115: "H", 119: "F"]
        if let ending = keys[event.keyCode] {
            if modifier == 1 { return esc + (appCursor ? "O" : "[") + ending }
            return esc + "[1;" + String(modifier) + ending
        }
        let functionKeys: [UInt16: String] = [122: "P", 120: "Q", 99: "R", 118: "S"]
        if let ending = functionKeys[event.keyCode] {
            return esc + (modifier == 1 ? "O" : "[1;" + String(modifier)) + ending
        }
        let numbered: [UInt16: Int] = [114: 2, 117: 3, 116: 5, 121: 6, 96: 15, 97: 17, 98: 18, 100: 19,
                                       101: 20, 109: 21, 103: 23, 111: 24]
        if let n = numbered[event.keyCode] {
            return esc + "[" + String(n) + (modifier == 1 ? "" : ";" + String(modifier)) + "~"
        }
        switch event.keyCode {
        case 36, 76: // Return / Enter
            if (disambiguate && modifier > 1) || reportAll {
                return modifier > 1 ? "\(esc)[13;\(modifier)u" : "\(esc)[13u"
            }
            return (alt ? esc : "") + "\r"
        case 48: // Tab
            if (disambiguate && (ctrl || alt)) || reportAll {
                return modifier > 1 ? "\(esc)[9;\(modifier)u" : "\(esc)[9u"
            }
            return shift ? esc + "[Z" : "\t"
        case 51: // Backspace
            if (disambiguate && modifier > 1) || reportAll {
                return modifier > 1 ? "\(esc)[127;\(modifier)u" : "\(esc)[127u"
            }
            return (alt ? esc : "") + "\u{7f}"
        case 53: // Escape
            if disambiguate || reportAll {
                return modifier > 1 ? "\(esc)[27;\(modifier)u" : "\(esc)[27u"
            }
            return esc
        default: break
        }
        guard let raw = event.charactersIgnoringModifiers, !raw.isEmpty else { return nil }
        // When Option is not Meta, let Option(+Shift)+key compose international characters
        // (@ | { } [ ] \ ~ etc.) and dead keys via AppKit text input even in Kitty-protocol apps.
        if alt && !ctrl && !optionIsMeta && event.characters != raw { return nil }
        if ((disambiguate && (ctrl || alt)) || reportAll),
           let scalar = baseScalar(for: event, raw: raw, shift: shift) {
            if reportText && !ctrl && !alt, let chars = event.characters, !chars.isEmpty {
                let cps = chars.unicodeScalars.map { String($0.value) }.joined(separator: ":")
                let mod = modifier > 1 ? String(modifier) : ""
                return "\(esc)[\(scalar.value);\(mod);\(cps)u"
            }
            return modifier > 1 ? "\(esc)[\(scalar.value);\(modifier)u" : "\(esc)[\(scalar.value)u"
        }
        if ctrl, raw.utf8.count == 1, let byte = raw.uppercased().utf8.first {
            let c: UInt8
            switch byte {
            case 0x40...0x5f: c = byte & 0x1f
            case 0x20, 0x32: c = 0
            case 0x2f: c = 0x1f
            case 0x33...0x37: c = byte - 0x33 + 27
            case 0x38, 0x3f: c = 127
            default: return nil
            }
            return (alt ? esc : "") + String(UnicodeScalar(c))
        }
        if alt && (optionIsMeta || event.characters == raw),
           raw.unicodeScalars.count == 1, let scalar = raw.unicodeScalars.first,
           scalar.value >= 32, scalar.value != 127, !(0xF700...0xF8FF).contains(scalar.value) {
            return esc + raw
        }
        return nil
    }

    // Native macOS line-editing muscle memory when at a standard shell prompt:
    // ⌘← (start of line), ⌘→ (end of line), ⌘⌫ (delete to start of line).
    static func macLineEdit(for event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command else { return nil }
        switch event.keyCode {
        case 123: return "\u{01}" // Ctrl-A
        case 124: return "\u{05}" // Ctrl-E
        case 51:  return "\u{15}" // Ctrl-U
        default:  return nil
        }
    }
}
