// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

enum TerminalKeys {
    static func sequence(for event: NSEvent, appCursor: Bool) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command) else { return nil }
        let shift = flags.contains(.shift), alt = flags.contains(.option), ctrl = flags.contains(.control)
        let modifier = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0)
        let esc = "\u{1b}"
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
        case 36, 76: return (alt ? esc : "") + "\r"
        case 48: return shift ? esc + "[Z" : "\t"
        case 51: return (alt ? esc : "") + "\u{7f}"
        case 53: return esc
        default: break
        }
        guard let raw = event.charactersIgnoringModifiers, !raw.isEmpty else { return nil }
        if ctrl, raw.utf8.count == 1, let byte = raw.uppercased().utf8.first {
            let c: UInt8
            switch byte {
            case 0x40...0x5f: c = byte & 0x1f
            case 0x20, 0x32: c = 0
            case 0x33...0x37: c = byte - 0x33 + 27
            case 0x38, 0x3f: c = 127
            default: return nil
            }
            return (alt ? esc : "") + String(UnicodeScalar(c))
        }
        if alt && event.characters == raw { return esc + raw }
        return nil
    }
}
