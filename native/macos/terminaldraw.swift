// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import CoreText

// Direct CoreText + CoreGraphics terminal renderer.
// Draws ASCII monospace runs via pre-cached CGGlyphs + CTFontDrawGlyphs with zero
// NSLayoutManager overhead, renders box-drawing/block/Braille glyphs with pixel-crisp
// vector geometry, and supports colored single/double/curly/dotted/dashed underlines.
final class TerminalRenderer {
    private(set) var font: NSFont
    private(set) var ctFonts: [CTFont] = []
    private(set) var cellWidth: CGFloat = 8
    private(set) var cellHeight: CGFloat = 18
    private(set) var ascent: CGFloat = 13
    private(set) var baselineOffset: CGFloat = 14
    private(set) var underlineThickness: CGFloat = 1
    private(set) var underlineOffset: CGFloat = 2
    private(set) var strikeOffset: CGFloat = 6
    private(set) var ligatures = false
    private(set) var lineHeightScale: CGFloat = 1.0

    // ASCII 32..126 -> CGGlyph for each of the 4 style faces (regular, bold, italic, bold+italic).
    private var asciiGlyphs: [[CGGlyph]] = []
    private var faceWidths: [CGFloat] = [8, 8, 8, 8]
    private var lineCache: [LineKey: (CTLine, CGFloat)] = [:]
    private var cgColorCache: [Int: CGColor] = [:]
    private var glyphBuf: [CGGlyph] = []
    private var posBuf: [CGPoint] = []

    private struct LineKey: Hashable {
        let face: Int
        let rgb: Int
        let text: String
        let kern: Bool
    }

    init(family: String = "", size: Double = 14, lineHeight: Double = 1.0, ligatures: Bool = false) {
        self.font = Self.resolveFont(family: family, size: size)
        self.lineHeightScale = CGFloat(max(0.85, min(lineHeight, 2.2)))
        self.ligatures = ligatures
        rebuildMetrics()
    }

    static func resolveFont(family: String, size: Double) -> NSFont {
        let pt = CGFloat(max(6, min(size, 72)))
        let candidates = family
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            .filter { !$0.isEmpty }
        for name in candidates {
            if let exact = NSFont(name: name, size: pt) { return exact }
            if let byFamily = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: pt) {
                return byFamily
            }
            let descriptor = NSFontDescriptor(fontAttributes: [.family: name])
            if let matched = NSFont(descriptor: descriptor, size: pt) { return matched }
        }
        return NSFont.monospacedSystemFont(ofSize: pt, weight: .regular)
    }

    @discardableResult
    func update(family: String, size: Double, lineHeight: Double, ligatures: Bool) -> Bool {
        let nextFont = Self.resolveFont(family: family, size: size)
        let nextScale = CGFloat(max(0.85, min(lineHeight, 2.2)))
        if nextFont == font && nextScale == lineHeightScale && ligatures == self.ligatures { return false }
        font = nextFont
        lineHeightScale = nextScale
        self.ligatures = ligatures
        rebuildMetrics()
        return true
    }

    private func rebuildMetrics() {
        func makeItalic(from base: NSFont) -> CTFont {
            let converted = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) as CTFont
            if CTFontGetSymbolicTraits(converted).contains(.traitItalic) {
                return converted
            }
            var slant = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
            return CTFontCreateCopyWithAttributes(base as CTFont, 0, &slant, nil)
        }
        func measureAdvance(_ ctFont: CTFont, fallback: NSFont) -> CGFloat {
            var sampleChar: UniChar = 77 // 'M'
            var sampleGlyph: CGGlyph = 0
            CTFontGetGlyphsForCharacters(ctFont, &sampleChar, &sampleGlyph, 1)
            var advance = CGSize.zero
            if sampleGlyph != 0 {
                CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &sampleGlyph, &advance, 1)
            }
            return advance.width > 0 ? advance.width : ("M" as NSString).size(withAttributes: [.font: fallback]).width
        }

        let regular = font
        let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        let italic = makeItalic(from: regular)
        let boldItalic = makeItalic(from: bold)
        ctFonts = [regular as CTFont, bold as CTFont, italic, boldItalic]

        let ct = ctFonts[0]
        faceWidths = ctFonts.map { measureAdvance($0, fallback: regular) }
        let rawWidth = faceWidths[0]
        // Keep exact advance when ligatures are enabled so multi-column CTLine runs stay locked to the cell grid.
        cellWidth = max(4, ligatures ? rawWidth : round(rawWidth * 2) / 2)

        ascent = CTFontGetAscent(ct)
        let descent = CTFontGetDescent(ct)
        let leading = max(0, CTFontGetLeading(ct))
        let baseHeight = ceil(ascent + descent + leading + 1)
        cellHeight = max(8, ceil(baseHeight * lineHeightScale))
        let extra = max(0, cellHeight - (ascent + descent))
        baselineOffset = floor(ascent + extra * 0.5)
        underlineThickness = max(1, round(CTFontGetUnderlineThickness(ct) * 2) / 2)
        underlineOffset = max(1.5, min(cellHeight - baselineOffset - underlineThickness, abs(CTFontGetUnderlinePosition(ct)) + 0.5))
        strikeOffset = round(CTFontGetXHeight(ct) * 0.52)

        asciiGlyphs = ctFonts.map { face in
            var chars = (32...126).map { UniChar($0) }
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            CTFontGetGlyphsForCharacters(face, &chars, &glyphs, chars.count)
            return glyphs
        }
        lineCache.removeAll(keepingCapacity: true)
    }

    func cgColor(_ rgb: Int) -> CGColor {
        if let cached = cgColorCache[rgb] { return cached }
        let color = CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                            green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        if cgColorCache.count >= 1024 { cgColorCache.removeAll(keepingCapacity: true) }
        cgColorCache[rgb] = color
        return color
    }

    func drawRun(_ run: ScreenRun, row: Int, originX: CGFloat, originY: CGFloat,
                 foregroundRGB: Int? = nil, forceUnderline: Bool = false, in cg: CGContext) {
        let fgRGB = foregroundRGB ?? run.fg
        let fgColor = cgColor(fgRGB)
        let faceIndex = (run.bold ? 1 : 0) + (run.italic ? 2 : 0)
        let x = originX + CGFloat(run.col) * cellWidth
        let y = originY + CGFloat(row) * cellHeight

        let scalars = run.text.unicodeScalars
        let isASCII = run.width == run.text.utf8.count
        if scalars.count == 1, let scalar = scalars.first,
           Self.drawBoxOrBlock(scalar.value, rect: CGRect(x: x, y: y, width: CGFloat(run.width) * cellWidth, height: cellHeight),
                               color: fgColor, in: cg) {
            // Crisp vector geometry already painted this cell.
        } else if !ligatures && isASCII && drawASCII(run.text, faceIndex: faceIndex, x: x, y: y, color: fgColor, in: cg) {
            // Fast CoreText glyph batch path succeeded.
        } else {
            drawCoreTextLine(run.text, faceIndex: faceIndex, rgb: fgRGB, color: fgColor,
                             runWidth: run.width, isASCII: isASCII, x: x, y: y, in: cg)
        }

        let style = forceUnderline && run.underlinestyle == 0 ? 1 : run.underlinestyle
        if style > 0 {
            let lineColor = run.underlinecolor.map(cgColor) ?? fgColor
            drawUnderline(style: style, x: x, originX: originX, rowY: y,
                          width: CGFloat(run.width) * cellWidth, color: lineColor, in: cg)
        }
        if run.strike {
            cg.setFillColor(fgColor)
            cg.fill(CGRect(x: x, y: y + baselineOffset - strikeOffset, width: CGFloat(run.width) * cellWidth, height: underlineThickness))
        }
    }

    private func drawASCII(_ text: String, faceIndex: Int, x: CGFloat, y: CGFloat, color: CGColor, in cg: CGContext) -> Bool {
        let table = asciiGlyphs[faceIndex]
        glyphBuf.removeAll(keepingCapacity: true)
        posBuf.removeAll(keepingCapacity: true)
        var col = 0
        for byte in text.utf8 {
            guard byte >= 32 && byte <= 126 else { return false }
            let glyph = table[Int(byte - 32)]
            if byte != 32 {
                guard glyph != 0 else { return false }
                glyphBuf.append(glyph)
                posBuf.append(CGPoint(x: x + CGFloat(col) * cellWidth, y: 0))
            }
            col += 1
        }
        guard !glyphBuf.isEmpty else { return true }
        cg.saveGState()
        // TerminalView is flipped (y increases downward); unflip around the row baseline for CoreText.
        cg.translateBy(x: 0, y: y + baselineOffset)
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(color)
        CTFontDrawGlyphs(ctFonts[faceIndex], glyphBuf, posBuf, glyphBuf.count, cg)
        cg.restoreGState()
        return true
    }

    private func drawCoreTextLine(_ text: String, faceIndex: Int, rgb: Int, color: CGColor,
                                  runWidth: Int, isASCII: Bool, x: CGFloat, y: CGFloat, in cg: CGContext) {
        let kernDelta = (ligatures && isASCII) ? cellWidth - faceWidths[faceIndex] : 0
        let useKern = abs(kernDelta) > 0.001
        let key = LineKey(face: faceIndex, rgb: rgb, text: text, kern: useKern)
        let line: CTLine
        let lineWidth: CGFloat
        if let cached = lineCache[key] {
            line = cached.0
            lineWidth = cached.1
        } else {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ctFonts[faceIndex],
                .foregroundColor: color,
                .ligature: ligatures ? 1 : 0,
            ]
            if useKern { attrs[.kern] = kernDelta }
            line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if lineCache.count >= 2048 { lineCache.removeAll(keepingCapacity: true) }
            lineCache[key] = (line, lineWidth)
        }
        let maxWidth = CGFloat(runWidth) * cellWidth
        cg.saveGState()
        if !isASCII || runWidth == 1 {
            cg.clip(to: CGRect(x: x, y: y, width: maxWidth, height: cellHeight))
            cg.translateBy(x: x, y: y + baselineOffset)
            if lineWidth > maxWidth + 0.5 && lineWidth > 0 {
                let scale = maxWidth / lineWidth
                cg.scaleBy(x: scale, y: -scale)
            } else {
                cg.scaleBy(x: 1, y: -1)
            }
        } else {
            cg.translateBy(x: x, y: y + baselineOffset)
            cg.scaleBy(x: 1, y: -1)
        }
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    private func drawUnderline(style: Int, x: CGFloat, originX: CGFloat, rowY: CGFloat,
                               width: CGFloat, color: CGColor, in cg: CGContext) {
        let t = underlineThickness
        let minY = rowY + baselineOffset + 1
        let maxY = rowY + cellHeight
        let baseY = rowY + baselineOffset + underlineOffset
        cg.saveGState()
        cg.setStrokeColor(color)
        cg.setFillColor(color)
        switch style {
        case 2: // Double underline
            let h = max(0.75, t * 0.75)
            let spacing = max(1.5, t * 1.5)
            let botY = max(minY, min(baseY + spacing, maxY - h))
            let topY = max(minY, min(baseY - 0.5, botY - h - 0.5))
            cg.fill(CGRect(x: x, y: topY, width: width, height: h))
            if botY > topY + 0.25 {
                cg.fill(CGRect(x: x, y: botY, width: width, height: h))
            }
        case 3: // Curly / undercurl (Neovim, Helix, LSP diagnostics)
            let lineWidth = max(1.0, t)
            let loY = minY + lineWidth * 0.5
            let hiY = max(loY, maxY - lineWidth * 0.5)
            let maxHalfSpan = max(0, (hiY - loY) * 0.5)
            let wantedAmp = max(1.3, min(2.2, cellHeight * 0.12))
            // Quadratic Bezier peak is 0.5 * amp; clamp so the stroked wave stays inside [minY, maxY].
            let amp = min(wantedAmp, maxHalfSpan * 2)
            let peak = amp * 0.5
            let midY = min(max(baseY + amp * 0.4, loY + peak), max(loY + peak, hiY - peak))
            let halfWave = max(2.5, cellWidth * 0.45)
            let startIndex = Int(floor((x - originX) / halfWave))
            var cx = originX + CGFloat(startIndex) * halfWave
            var up = (startIndex & 1) == 0
            cg.clip(to: CGRect(x: x, y: rowY, width: width, height: cellHeight))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx, y: midY))
            while cx < x + width {
                let nextX = cx + halfWave
                let ctrlX = (cx + nextX) * 0.5
                let ctrlY = up ? midY - amp : midY + amp
                path.addQuadCurve(to: CGPoint(x: nextX, y: midY), control: CGPoint(x: ctrlX, y: ctrlY))
                cx = nextX
                up.toggle()
            }
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.addPath(path)
            cg.strokePath()
        case 4: // Dotted
            let cy = min(max(baseY + t * 0.5, minY + t * 0.5), max(minY + t * 0.5, maxY - t * 0.5))
            let lengths: [CGFloat] = [t * 1.2, t * 1.8]
            let period = lengths[0] + lengths[1]
            let rawPhase = (x - originX).truncatingRemainder(dividingBy: period)
            let phase = rawPhase < 0 ? rawPhase + period : rawPhase
            cg.setLineWidth(t)
            cg.setLineDash(phase: phase, lengths: lengths)
            cg.move(to: CGPoint(x: x, y: cy))
            cg.addLine(to: CGPoint(x: x + width, y: cy))
            cg.strokePath()
        case 5: // Dashed
            let cy = min(max(baseY + t * 0.5, minY + t * 0.5), max(minY + t * 0.5, maxY - t * 0.5))
            let lengths: [CGFloat] = [max(3, cellWidth * 0.45), max(2, cellWidth * 0.25)]
            let period = lengths[0] + lengths[1]
            let rawPhase = (x - originX).truncatingRemainder(dividingBy: period)
            let phase = rawPhase < 0 ? rawPhase + period : rawPhase
            cg.setLineWidth(t)
            cg.setLineDash(phase: phase, lengths: lengths)
            cg.move(to: CGPoint(x: x, y: cy))
            cg.addLine(to: CGPoint(x: x + width, y: cy))
            cg.strokePath()
        default: // Single
            let uy = min(max(baseY, minY), max(minY, maxY - t))
            cg.fill(CGRect(x: x, y: uy, width: width, height: t))
        }
        cg.restoreGState()
    }

    // Pixel-crisp geometric drawing for Box Drawing (U+2500..U+257F), Block Elements (U+2580..U+259F),
    // and Braille Patterns (U+2800..U+28FF) so TUIs (tmux, lazygit, btop, nvim, Claude Code) have zero seams.
    static func drawBoxOrBlock(_ scalar: UInt32, rect: CGRect, color: CGColor, in cg: CGContext) -> Bool {
        if (0x2580...0x259F).contains(scalar) {
            return drawBlockElement(scalar, rect: rect, color: color, in: cg)
        }
        if (0x2800...0x28FF).contains(scalar) {
            drawBraille(scalar, rect: rect, color: color, in: cg)
            return true
        }
        if (0x2500...0x257F).contains(scalar) {
            return drawBoxDrawing(scalar, rect: rect, color: color, in: cg)
        }
        return false
    }

    private static func drawBraille(_ scalar: UInt32, rect: CGRect, color: CGColor, in cg: CGContext) {
        let bits = scalar - 0x2800
        if bits == 0 { return }
        let dx = rect.width / 2
        let dy = rect.height / 4
        let dotW = max(1, floor(dx * 0.65))
        let dotH = max(1, floor(dy * 0.65))
        let padX = (dx - dotW) * 0.5
        let padY = (dy - dotH) * 0.5
        let positions: [(Int, Int)] = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (0, 3), (1, 3)]
        cg.setFillColor(color)
        for (bit, pos) in positions.enumerated() where (bits & (1 << bit)) != 0 {
            cg.fill(CGRect(x: rect.minX + CGFloat(pos.0) * dx + padX,
                           y: rect.minY + CGFloat(pos.1) * dy + padY,
                           width: dotW, height: dotH))
        }
    }

    private static func drawBlockElement(_ scalar: UInt32, rect: CGRect, color: CGColor, in cg: CGContext) -> Bool {
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setShouldAntialias(false)
        cg.setFillColor(color)
        let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height
        switch scalar {
        case 0x2580: cg.fill(CGRect(x: x, y: y, width: w, height: h * 0.5)) // Upper half
        case 0x2581...0x2588: // Lower 1/8 .. full block
            let frac = CGFloat(scalar - 0x2580) / 8.0
            let bh = h * frac
            cg.fill(CGRect(x: x, y: y + h - bh, width: w, height: bh))
        case 0x2589...0x258F: // Left 7/8 .. 1/8
            let frac = CGFloat(0x2590 - scalar) / 8.0
            cg.fill(CGRect(x: x, y: y, width: w * frac, height: h))
        case 0x2590: cg.fill(CGRect(x: x + w * 0.5, y: y, width: w * 0.5, height: h)) // Right half
        case 0x2591: // Light shade
            cg.setFillColor(color.copy(alpha: 0.25) ?? color)
            cg.fill(rect)
        case 0x2592: // Medium shade
            cg.setFillColor(color.copy(alpha: 0.5) ?? color)
            cg.fill(rect)
        case 0x2593: // Dark shade
            cg.setFillColor(color.copy(alpha: 0.75) ?? color)
            cg.fill(rect)
        case 0x2594: cg.fill(CGRect(x: x, y: y, width: w, height: h / 8.0)) // Upper 1/8
        case 0x2595: cg.fill(CGRect(x: x + w * 7.0 / 8.0, y: y, width: w / 8.0, height: h)) // Right 1/8
        case 0x2596...0x259F: // Quadrants
            let masks: [UInt8] = [0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110]
            let mask = masks[Int(scalar - 0x2596)]
            let hw = w * 0.5, hh = h * 0.5
            if (mask & 0b0001) != 0 { cg.fill(CGRect(x: x, y: y, width: hw, height: hh)) }
            if (mask & 0b0010) != 0 { cg.fill(CGRect(x: x + hw, y: y, width: hw, height: hh)) }
            if (mask & 0b0100) != 0 { cg.fill(CGRect(x: x, y: y + hh, width: hw, height: hh)) }
            if (mask & 0b1000) != 0 { cg.fill(CGRect(x: x + hw, y: y + hh, width: hw, height: hh)) }
        default: return false
        }
        return true
    }

    private static func drawBoxDrawing(_ scalar: UInt32, rect: CGRect, color: CGColor, in cg: CGContext) -> Bool {
        // Weight per arm: 0 = none, 1 = light, 2 = heavy, 3 = double (left, right, up, down)
        let light = max(1.0, round(rect.width / 8.0 * 2) / 2)
        let heavy = max(2.0, light * 2.0)
        let cx = floor(rect.midX) + (light.truncatingRemainder(dividingBy: 2) == 1 ? 0.5 : 0)
        let cy = floor(rect.midY) + (light.truncatingRemainder(dividingBy: 2) == 1 ? 0.5 : 0)

        // Rounded corners (╭ ╮ ╯ ╰) — heavily used by modern TUIs (Claude Code, Codex, lazygit, btop).
        if (0x256D...0x2570).contains(scalar) {
            cg.saveGState()
            cg.setStrokeColor(color)
            cg.setLineWidth(light)
            let r = max(0, min(min(cx - rect.minX, rect.maxX - cx), min(cy - rect.minY, rect.maxY - cy)))
            let path = CGMutablePath()
            switch scalar {
            case 0x256D: // ╭
                path.move(to: CGPoint(x: rect.maxX, y: cy))
                path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: cx, y: rect.maxY), radius: r)
                path.addLine(to: CGPoint(x: cx, y: rect.maxY))
            case 0x256E: // ╮
                path.move(to: CGPoint(x: rect.minX, y: cy))
                path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: cx, y: rect.maxY), radius: r)
                path.addLine(to: CGPoint(x: cx, y: rect.maxY))
            case 0x256F: // ╯
                path.move(to: CGPoint(x: rect.minX, y: cy))
                path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: cx, y: rect.minY), radius: r)
                path.addLine(to: CGPoint(x: cx, y: rect.minY))
            default: // ╰ 0x2570
                path.move(to: CGPoint(x: rect.maxX, y: cy))
                path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: cx, y: rect.minY), radius: r)
                path.addLine(to: CGPoint(x: cx, y: rect.minY))
            }
            cg.addPath(path)
            cg.strokePath()
            cg.restoreGState()
            return true
        }

        // Standard light/heavy/double straight lines & junctions.
        let arms: (Int, Int, Int, Int)? // (left, right, up, down)
        switch scalar {
        case 0x2500: arms = (1, 1, 0, 0) // ─
        case 0x2501: arms = (2, 2, 0, 0) // ━
        case 0x2502: arms = (0, 0, 1, 1) // │
        case 0x2503: arms = (0, 0, 2, 2) // ┃
        case 0x250C: arms = (0, 1, 0, 1) // ┌
        case 0x250F: arms = (0, 2, 0, 2) // ┏
        case 0x2510: arms = (1, 0, 0, 1) // ┐
        case 0x2513: arms = (2, 0, 0, 2) // ┓
        case 0x2514: arms = (0, 1, 1, 0) // └
        case 0x2517: arms = (0, 2, 2, 0) // ┗
        case 0x2518: arms = (1, 0, 1, 0) // ┘
        case 0x251B: arms = (2, 0, 2, 0) // ┛
        case 0x251C: arms = (0, 1, 1, 1) // ├
        case 0x2523: arms = (0, 2, 2, 2) // ┣
        case 0x2524: arms = (1, 0, 1, 1) // ┤
        case 0x252B: arms = (2, 0, 2, 2) // ┫
        case 0x252C: arms = (1, 1, 0, 1) // ┬
        case 0x2533: arms = (2, 2, 0, 2) // ┳
        case 0x2534: arms = (1, 1, 1, 0) // ┴
        case 0x253B: arms = (2, 2, 2, 0) // ┻
        case 0x253C: arms = (1, 1, 1, 1) // ┼
        case 0x254B: arms = (2, 2, 2, 2) // ╋
        case 0x2550: arms = (3, 3, 0, 0) // ═
        case 0x2551: arms = (0, 0, 3, 3) // ║
        case 0x2554: arms = (0, 3, 0, 3) // ╔
        case 0x2557: arms = (3, 0, 0, 3) // ╗
        case 0x255A: arms = (0, 3, 3, 0) // ╚
        case 0x255D: arms = (3, 0, 3, 0) // ╝
        case 0x2560: arms = (0, 3, 3, 3) // ╠
        case 0x2563: arms = (3, 0, 3, 3) // ╣
        case 0x2566: arms = (3, 3, 0, 3) // ╦
        case 0x2569: arms = (3, 3, 3, 0) // ╩
        case 0x256C: arms = (3, 3, 3, 3) // ╬
        case 0x2574: arms = (1, 0, 0, 0) // ╴
        case 0x2575: arms = (0, 0, 1, 0) // ╵
        case 0x2576: arms = (0, 1, 0, 0) // ╶
        case 0x2577: arms = (0, 0, 0, 1) // ╷
        case 0x2578: arms = (2, 0, 0, 0) // ╸
        case 0x2579: arms = (0, 0, 2, 0) // ╹
        case 0x257A: arms = (0, 2, 0, 0) // ╺
        case 0x257B: arms = (0, 0, 0, 2) // ╻
        default: arms = nil
        }
        guard let (l, r, u, d) = arms else { return false }
        cg.saveGState()
        cg.setShouldAntialias(false)
        cg.setFillColor(color)
        let gap = max(1.5, light)
        if l == 3 || r == 3 || u == 3 || d == 3 {
            let half = light * 0.5
            let yTop = cy - gap, yBot = cy + gap
            let xLeft = cx - gap, xRight = cx + gap
            let xOuterL = xLeft - half, xInnerL = xLeft + half
            let xInnerR = xRight - half, xOuterR = xRight + half
            let yOuterT = yTop - half, yInnerT = yTop + half
            let yInnerB = yBot - half, yOuterB = yBot + half
            func hSegment(_ x0: CGFloat, _ x1: CGFloat, _ yCenter: CGFloat) {
                if x1 > x0 { cg.fill(CGRect(x: x0, y: yCenter - half, width: x1 - x0, height: light)) }
            }
            func vSegment(_ y0: CGFloat, _ y1: CGFloat, _ xCenter: CGFloat) {
                if y1 > y0 { cg.fill(CGRect(x: xCenter - half, y: y0, width: light, height: y1 - y0)) }
            }
            if l == 3 {
                hSegment(rect.minX, u == 3 ? xInnerL : (r == 3 ? cx : xOuterR), yTop)
                hSegment(rect.minX, d == 3 ? xInnerL : (r == 3 ? cx : xOuterR), yBot)
            }
            if r == 3 {
                hSegment(u == 3 ? xInnerR : (l == 3 ? cx : xOuterL), rect.maxX, yTop)
                hSegment(d == 3 ? xInnerR : (l == 3 ? cx : xOuterL), rect.maxX, yBot)
            }
            if u == 3 {
                vSegment(rect.minY, l == 3 ? yInnerT : (d == 3 ? cy : yOuterB), xLeft)
                vSegment(rect.minY, r == 3 ? yInnerT : (d == 3 ? cy : yOuterB), xRight)
            }
            if d == 3 {
                vSegment(l == 3 ? yInnerB : (u == 3 ? cy : yOuterT), rect.maxY, xLeft)
                vSegment(r == 3 ? yInnerB : (u == 3 ? cy : yOuterT), rect.maxY, xRight)
            }
        } else {
            func hBar(_ x0: CGFloat, _ x1: CGFloat, _ weight: Int) {
                let w = weight == 2 ? heavy : light
                cg.fill(CGRect(x: x0, y: cy - w * 0.5, width: x1 - x0, height: w))
            }
            func vBar(_ y0: CGFloat, _ y1: CGFloat, _ weight: Int) {
                let w = weight == 2 ? heavy : light
                cg.fill(CGRect(x: cx - w * 0.5, y: y0, width: w, height: y1 - y0))
            }
            let maxV = max(u, d)
            let maxH = max(l, r)
            let halfV = (maxV == 2 ? heavy : light) * 0.5
            let halfH = (maxH == 2 ? heavy : light) * 0.5
            if l > 0 { hBar(rect.minX, cx + halfV, l) }
            if r > 0 { hBar(cx - halfV, rect.maxX, r) }
            if u > 0 { vBar(rect.minY, cy + halfH, u) }
            if d > 0 { vBar(cy - halfH, rect.maxY, d) }
        }
        cg.restoreGState()
        return true
    }
}
