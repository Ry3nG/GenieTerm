// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

enum GTButtonRole {
    case primary
    case secondary
    case ghost
    case destructive
}

// Unified macOS-native button style with real hover and press feedback across
// every tool panel, modal, and settings view.
struct GTButtonStyle: ButtonStyle {
    let role: GTButtonRole
    var compact = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let active = configuration.isPressed
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: role == .primary ? .semibold : .medium))
            .foregroundColor(foreground)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(minHeight: compact ? 24 : 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background(pressed: active)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(border(pressed: active), lineWidth: 1))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { inside in
                hovered = inside
                if enabled {
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            }
            .onDisappear { if hovered { hovered = false; NSCursor.pop() } }
            .animation(.easeOut(duration: 0.1), value: hovered)
    }

    private var foreground: Color {
        switch role {
        case .primary: return .white
        case .secondary: return Color(nsColor: Chrome.text)
        case .ghost: return Color(nsColor: hovered ? Chrome.text : Chrome.secondary)
        case .destructive: return Color.red
        }
    }

    private func background(pressed: Bool) -> Color {
        switch role {
        case .primary:
            let base = Color(nsColor: Chrome.accent)
            if pressed { return base.opacity(0.82) }
            return hovered ? base.opacity(0.92) : base
        case .secondary:
            if pressed { return Color(nsColor: Chrome.pressed) }
            return Color(nsColor: hovered ? Chrome.hover : Chrome.control)
        case .ghost:
            if pressed { return Color(nsColor: Chrome.pressed) }
            return hovered ? Color(nsColor: Chrome.hover) : .clear
        case .destructive:
            if pressed { return Color.red.opacity(0.26) }
            return Color.red.opacity(hovered ? 0.2 : 0.12)
        }
    }

    private func border(pressed: Bool) -> Color {
        switch role {
        case .primary: return .white.opacity(0.14)
        case .secondary: return Color(nsColor: hovered || pressed ? Chrome.line : Chrome.line.withAlphaComponent(0.85))
        case .ghost: return hovered ? Color(nsColor: Chrome.line.withAlphaComponent(0.6)) : .clear
        case .destructive: return Color.red.opacity(hovered ? 0.45 : 0.28)
        }
    }
}

extension ButtonStyle where Self == GTButtonStyle {
    static var gtPrimary: GTButtonStyle { GTButtonStyle(role: .primary) }
    static var gtPrimaryCompact: GTButtonStyle { GTButtonStyle(role: .primary, compact: true) }
    static var gtSecondary: GTButtonStyle { GTButtonStyle(role: .secondary) }
    static var gtSecondaryCompact: GTButtonStyle { GTButtonStyle(role: .secondary, compact: true) }
    static var gtGhost: GTButtonStyle { GTButtonStyle(role: .ghost) }
    static var gtGhostCompact: GTButtonStyle { GTButtonStyle(role: .ghost, compact: true) }
    static var gtDestructive: GTButtonStyle { GTButtonStyle(role: .destructive) }
    static var gtDestructiveCompact: GTButtonStyle { GTButtonStyle(role: .destructive, compact: true) }
}

@MainActor
struct GTIconButton: View {
    let symbol: String
    let label: String
    var tint: Color? = nil
    var size: CGFloat = 26
    var symbolSize: CGFloat = 12
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundColor(tint ?? Color(nsColor: hovered ? Chrome.text : Chrome.secondary))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered && enabled ? Color(nsColor: Chrome.hover) : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .help(label)
        .accessibilityLabel(label)
        .onHover { inside in
            hovered = inside
            if enabled {
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
        .onDisappear { if hovered { hovered = false; NSCursor.pop() } }
        .animation(.easeOut(duration: 0.1), value: hovered)
    }
}

@MainActor
struct GTSegmentedControl: View {
    let options: [(String, String)]
    @Binding var selection: String
    var compact = false
    @State private var hovered: String?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let value = options[i].0
                let label = options[i].1
                let active = selection == value
                Button {
                    if selection != value { selection = value }
                } label: {
                    Text(label)
                        .font(.system(size: compact ? 11.5 : 12, weight: active ? .semibold : .medium))
                        .foregroundColor(Color(nsColor: active ? Chrome.text : (hovered == value ? Chrome.text : Chrome.secondary)))
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 9 : 11)
                        .frame(height: compact ? 22 : 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(active ? Color(nsColor: Chrome.hover) : (hovered == value ? Color(nsColor: Chrome.hover).opacity(0.45) : .clear))
                                .shadow(color: active ? .black.opacity(0.14) : .clear, radius: 1.5, y: 0.5)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(active ? Color(nsColor: Chrome.line) : .clear, lineWidth: 0.75)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
                .onHover { inside in
                    if inside { hovered = value } else if hovered == value { hovered = nil }
                }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Chrome.control)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

struct GTPopupOption: Identifiable, Hashable {
    let value: String
    let label: String
    var detail: String = ""
    var swatches: [Color] = []
    var id: String { value }
}

// Floating popover selector — replaces cramped inline accordions with a crisp
// macOS pop-up button and elevated menu popover (with optional theme swatches).
@MainActor
struct GTPopupPicker: View {
    let title: String
    let options: [GTPopupOption]
    @Binding var selection: String
    var placeholder = "Select"
    var searchable: Bool? = nil
    @State private var open = false
    @State private var triggerHover = false
    @State private var query = ""
    @State private var hovered: String?

    private var current: GTPopupOption? { options.first { $0.value == selection } }
    private var showSearch: Bool { searchable ?? (options.count > 6) }
    private var filtered: [GTPopupOption] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return options }
        return options.filter {
            $0.label.localizedCaseInsensitiveContains(q) ||
            $0.value.localizedCaseInsensitiveContains(q) ||
            $0.detail.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Button {
            query = ""
            open.toggle()
        } label: {
            HStack(spacing: 7) {
                if let swatches = current?.swatches, !swatches.isEmpty {
                    swatchStrip(swatches)
                }
                Text(current?.label ?? (selection.isEmpty ? placeholder : selection))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(nsColor: Chrome.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(Color(nsColor: Chrome.secondary))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: triggerHover || open ? Chrome.hover : Chrome.control)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: open ? Chrome.accent : Chrome.line), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .onHover { triggerHover = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if showSearch {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                        TextField("Filter…", text: $query)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .onSubmit {
                                if let first = filtered.first {
                                    selection = first.value
                                    open = false
                                }
                            }
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(nsColor: Chrome.secondary))
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    Color(nsColor: Chrome.subtleLine).frame(height: 1)
                }
                let rows = filtered
                if rows.isEmpty {
                    Text("No matching options")
                        .font(.system(size: 12))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(rows) { option in
                                let selected = option.value == selection
                                Button {
                                    if selection != option.value { selection = option.value }
                                    open = false
                                } label: {
                                    HStack(spacing: 8) {
                                        if !option.swatches.isEmpty { swatchStrip(option.swatches) }
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(option.label)
                                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                                .foregroundColor(Color(nsColor: Chrome.text))
                                                .lineLimit(1).truncationMode(.middle)
                                            if !option.detail.isEmpty {
                                                Text(option.detail)
                                                    .font(.system(size: 10.5))
                                                    .foregroundColor(Color(nsColor: Chrome.secondary))
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(Color(nsColor: Chrome.accent))
                                        }
                                    }
                                    .padding(.horizontal, 9)
                                    .frame(minHeight: 28)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? Color(nsColor: Chrome.accent).opacity(0.14)
                                              : (hovered == option.value ? Color(nsColor: Chrome.hover) : .clear)))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { inside in
                                    if inside { hovered = option.value } else if hovered == option.value { hovered = nil }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: CGFloat(min(rows.count, 8) * 30 + 12))
                }
            }
            .frame(width: 248)
            .background(Color(nsColor: Chrome.raised))
        }
    }

    private func swatchStrip(_ colors: [Color]) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(colors.prefix(4).enumerated()), id: \.offset) { _, color in
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
            }
        }
    }
}

@MainActor
struct GTSearchField<Trailing: View>: View {
    let placeholder: String
    @Binding var text: String
    @ViewBuilder var trailing: () -> Trailing
    @FocusState private var focused: Bool

    init(_ placeholder: String, text: Binding<String>, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.placeholder = placeholder
        self._text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(Color(nsColor: focused ? Chrome.accent : Chrome.secondary))
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
            trailing()
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Chrome.control)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color(nsColor: focused ? Chrome.accent : Chrome.line), lineWidth: 1))
    }
}

@MainActor
struct GTTextField: View {
    let placeholder: String
    @Binding var text: String
    var alignment: TextAlignment = .leading
    var monospaced = false
    var accessibility: String? = nil
    var onCommit: (() -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
            .multilineTextAlignment(alignment)
            .focused($focused)
            .onSubmit { onCommit?() }
            .onChange(of: focused) { active in if !active { onCommit?() } }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: Chrome.control)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: focused ? Chrome.accent : Chrome.line), lineWidth: 1))
            .accessibilityLabel(accessibility ?? placeholder)
    }
}

@MainActor
struct GTSecureField: View {
    let placeholder: String
    @Binding var text: String
    var onCommit: (() -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        SecureField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .focused($focused)
            .onSubmit { onCommit?() }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: Chrome.control)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: focused ? Chrome.accent : Chrome.line), lineWidth: 1))
    }
}

@MainActor
struct GTKeycap: View {
    let shortcut: String

    var body: some View {
        Text(shortcut)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundColor(Color(nsColor: Chrome.secondary))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(nsColor: Chrome.control)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color(nsColor: Chrome.line), lineWidth: 0.75))
    }
}

func colorFromHex(_ raw: String?) -> Color? {
    guard var hex = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else { return nil }
    if hex.hasPrefix("#") { hex.removeFirst() }
    guard hex.count == 6, let rgb = Int(hex, radix: 16) else { return nil }
    return Color(red: Double((rgb >> 16) & 0xFF) / 255,
                 green: Double((rgb >> 8) & 0xFF) / 255,
                 blue: Double(rgb & 0xFF) / 255)
}

// MARK: - Calm Native Loading & Motion Primitives

@MainActor
struct GTSpinner: View {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 1.75
    var tint: Color = Color(nsColor: Chrome.accent)
    @State private var spinning = false

    var body: some View {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack {
            Circle()
                .stroke(tint.opacity(0.22), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: 0.68)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(reduced ? nil : .linear(duration: 0.85).repeatForever(autoreverses: false), value: spinning)
        }
        .frame(width: size, height: size)
        .onAppear { spinning = true }
        .onDisappear { spinning = false }
    }
}

@MainActor
struct GTActivityDot: View {
    var color: Color = Color(nsColor: Chrome.accent)
    var size: CGFloat = 7
    @State private var pulse = false

    var body: some View {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack {
            if !reduced {
                Circle()
                    .fill(color.opacity(pulse ? 0 : 0.42))
                    .frame(width: size, height: size)
                    .scaleEffect(pulse ? 2.4 : 1.0)
                    .animation(.easeOut(duration: 1.25).repeatForever(autoreverses: false), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
        .onAppear { pulse = true }
        .onDisappear { pulse = false }
    }
}

@MainActor
struct GTProgressBar: View {
    var tint: Color = Color(nsColor: Chrome.accent)
    var height: CGFloat = 2
    @State private var phase: CGFloat = -0.35

    var body: some View {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        GeometryReader { geo in
            let w = geo.size.width
            let barW = max(28, w * 0.32)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(
                        colors: [tint.opacity(0.15), tint, tint.opacity(0.15)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .frame(width: barW)
                    .offset(x: reduced ? (w - barW) * 0.5 : phase * (w + barW) - barW)
            }
            .clipped()
        }
        .frame(height: height)
        .clipShape(Capsule())
        .onAppear {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: false)) {
                phase = 1.0
            }
        }
    }
}

@MainActor
struct GTThinkingDots: View {
    var tint: Color = Color(nsColor: Chrome.accent)
    @State private var active = false

    var body: some View {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
                    .opacity(reduced ? 0.65 : (active ? 1.0 : 0.25))
                    .scaleEffect(reduced ? 1.0 : (active ? 1.05 : 0.78))
                    .animation(
                        reduced ? nil : .easeInOut(duration: 0.65)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.16),
                        value: active
                    )
            }
        }
        .onAppear { active = true }
        .onDisappear { active = false }
    }
}

@MainActor
struct GTSkeletonList: View {
    var rows: Int = 5
    var rowHeight: CGFloat = 34
    @State private var dim = false

    var body: some View {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(nsColor: Chrome.control))
                        .frame(width: 44, height: 11)
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(nsColor: Chrome.control))
                            .frame(width: CGFloat(120 + (index * 37) % 110), height: 10)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color(nsColor: Chrome.control).opacity(0.65))
                            .frame(width: CGFloat(74 + (index * 29) % 60), height: 8)
                    }
                    Spacer()
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(nsColor: Chrome.control).opacity(0.7))
                        .frame(width: 48, height: 18)
                }
                .padding(.horizontal, 12)
                .frame(height: rowHeight)
                .overlay(alignment: .bottom) {
                    if index < rows - 1 {
                        Color(nsColor: Chrome.subtleLine).frame(height: 1).padding(.horizontal, 12)
                    }
                }
            }
        }
        .opacity(reduced ? 0.7 : (dim ? 0.45 : 0.88))
        .animation(reduced ? nil : .easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
        .onDisappear { dim = false }
    }
}

@MainActor
struct GTLoadingState: View {
    let symbol: String
    let title: String
    var detail: String = ""

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: Chrome.accent).opacity(0.11))
                    .frame(width: 42, height: 42)
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(nsColor: Chrome.accent))
            }
            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color(nsColor: Chrome.text))
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(Color(nsColor: Chrome.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            GTProgressBar()
                .frame(width: 156)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
