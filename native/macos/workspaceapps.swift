// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

enum AppSlot: String, CaseIterable {
    case inline = "term:vdomblockid"
    case toolbar = "term:vdomtoolbarblockid"
}

@MainActor
final class EmbeddedApp: NSView {
    let slot: AppSlot
    let view: NativeVDomView
    var id: String { view.blockID }
    var height = "1.5em"
    var closeObserver: UUID?
    var action: ((Bool) -> Void)?
    private let toggle = NSButton()
    private let dismiss = NSButton()

    init(slot: AppSlot, view: NativeVDomView) {
        self.slot = slot
        self.view = view
        super.init(frame: .zero)
        addSubview(view)
        if slot == .inline {
            toggle.controlSize = .small
            toggle.bezelStyle = .rounded
            toggle.target = self
            toggle.action = #selector(switchMode)
            addSubview(toggle)
        }
        dismiss.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close App")
        dismiss.imagePosition = .imageOnly
        dismiss.toolTip = "Close App"
        dismiss.isBordered = false
        dismiss.controlSize = .small
        dismiss.target = self
        dismiss.action = #selector(closeApp)
        addSubview(dismiss)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func switchMode() { action?(false) }
    @objc private func closeApp() { action?(true) }

    // The CLI accepts CSS lengths. Keep both the toolbar and the shell reachable.
    func toolbarHeight(available: CGFloat) -> CGFloat {
        let value = height.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let units: [(String, CGFloat)] = [("rem", 16), ("em", 16), ("px", 1), ("%", available / 100), ("", 1)]
        for (unit, scale) in units where value.hasSuffix(unit) {
            if let amount = Double(value.dropLast(unit.count)), amount.isFinite {
                return min(available / 2, max(22, CGFloat(amount) * scale))
            }
        }
        return min(available / 2, 24)
    }

    func place(in frame: NSRect, showingApp: Bool) {
        self.frame = frame
        let bar = bounds.divided(atDistance: min(24, bounds.height), from: .maxYEdge)
        dismiss.frame = NSRect(x: max(0, bounds.width - 24), y: bar.slice.minY, width: 24, height: bar.slice.height)
        if slot == .toolbar {
            view.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - 24), height: bounds.height)
        } else {
            toggle.title = showingApp ? "Show Terminal" : "Show App"
            toggle.frame = NSRect(x: 6, y: bar.slice.minY, width: min(110, max(0, bounds.width - 36)), height: bar.slice.height)
            view.isHidden = !showingApp
            if showingApp { view.frame = bar.remainder }
        }
    }
}

extension BlockPane {
    var inlineApp: EmbeddedApp? { meta["term:mode"] as? String == "vdom" ? apps[.inline] : nil }

    func layoutContent(_ frame: NSRect) {
        var remaining = frame
        if let toolbar = apps[.toolbar] {
            let split = remaining.divided(atDistance: toolbar.toolbarHeight(available: frame.height), from: .maxYEdge)
            toolbar.place(in: split.slice, showingApp: true)
            remaining = split.remainder
        }
        if let app = inlineApp {
            body.removeFromSuperview()
            app.place(in: remaining, showingApp: true)
            return
        }
        if let app = apps[.inline] {
            let split = remaining.divided(atDistance: min(24, remaining.height), from: .maxYEdge)
            app.place(in: split.slice, showingApp: false)
            remaining = split.remainder
        }
        if body.superview == nil { addSubview(body); terminal?.resumeDisplay() }
        commandDockHeight = 0
        if let window, let nav = ToolPanels.shared.surface(in: window) {
            commandDockHeight = nav.dockHeight(for: body, size: remaining.size)
            if commandDockHeight > 0 {
                remaining = remaining.divided(atDistance: commandDockHeight, from: .minYEdge).remainder
            }
            nav.needsLayout = true
        }
        body.frame = remaining
    }

    func linkedApp(_ slot: AppSlot) -> String? {
        guard let id = meta[slot.rawValue] as? String, UUID(uuidString: id) != nil,
              (object["subblockids"] as? [String])?.contains(id) == true else { return nil }
        return id
    }
}

extension WorkspaceManager {
    func embedded(_ id: String) -> EmbeddedApp? {
        for tab in tabs.values {
            for pane in tab.panes.values {
                if let app = pane.apps.values.first(where: { $0.id == id }) { return app }
            }
        }
        return nil
    }

    func removeApp(_ slot: AppSlot, from pane: BlockPane) {
        guard let app = pane.apps.removeValue(forKey: slot) else { return }
        app.view.dispose()
        if let observer = app.closeObserver { client.removeObserver(observer) }
        client.unregisterRoute("feblock:" + app.id)
        app.removeFromSuperview()
    }

    func reconcileApps(_ pane: BlockPane) async {
        guard let tab = tabs.values.first(where: { $0.panes[pane.id] === pane }) else { return }
        let previous = pane.body.superview == nil ? pane.apps[.inline]?.id : nil
        for slot in AppSlot.allCases {
            guard pane.linkedApp(slot) != pane.apps[slot]?.id else { continue }
            removeApp(slot, from: pane)
            guard let id = pane.linkedApp(slot), embedded(id) == nil,
                  let child = try? await object("block:" + id), child["parentoref"] as? String == "block:" + pane.id,
                  (child["meta"] as? ToolData)?["view"] as? String == "vdom", pane.linkedApp(slot) == id else { continue }
            let view = NativeVDomView(client: client, block: child, open: opener(tabID: tab.id, blockID: pane.id))
            let app = EmbeddedApp(slot: slot, view: view)
            pane.apps[slot] = app
            pane.addSubview(app)
            client.registerRoute("feblock:" + id)
            app.closeObserver = client.observe("blockclose", scope: "block:" + id) { [weak self, weak pane] _ in
                guard let self, let pane else { return }
                self.enqueue { try await self.closeApp(slot, id: id, in: pane, deleted: true) }
            }
            view.closeEmbedded = { [weak self, weak pane] route in
                guard let self, let pane else { return }
                self.enqueue {
                    guard let current = pane.apps[slot]?.view, current.route == route, !current.persist else { return }
                    try await self.closeApp(slot, id: id, in: pane)
                }
            }
            app.action = { [weak self, weak pane] close in
                guard let self, let pane else { return }
                self.enqueue {
                    guard pane.apps[slot]?.id == id else { return }
                    if close { try await self.closeApp(slot, id: id, in: pane) }
                    else {
                        let mode = pane.inlineApp == nil ? "vdom" : "term"
                        try await self.setAppMeta(["term:mode": mode], in: pane)
                    }
                }
            }
        }
        pane.needsLayout = true
        pane.layoutSubtreeIfNeeded()
        if previous != pane.inlineApp?.id, pane.focused { pane.focus() }
    }

    private func setAppMeta(_ meta: ToolData, in pane: BlockPane) async throws {
        let ref = "block:" + pane.id
        _ = try await client.rpc("setmeta", ["oref": ref, "meta": meta])
        let obj = try await object(ref)
        update(pane, object: obj)
        await reconcileApps(pane)
    }

    func closeApp(_ slot: AppSlot, id: String, in pane: BlockPane, deleted: Bool = false) async throws {
        guard pane.meta[slot.rawValue] as? String == id,
              tabs.values.contains(where: { $0.panes[pane.id] === pane }) else { return }
        if !deleted {
            guard pane.apps[slot]?.id == id else { return }
            _ = try await client.rpc("deletesubblock", ["blockid": id])
        }
        // External deletion can also mean the whole terminal was removed.
        guard let parent = try? await object("block:" + pane.id),
              (parent["meta"] as? ToolData)?[slot.rawValue] as? String == id else { return }
        var meta: ToolData = [slot.rawValue: NSNull()]
        if slot == .inline { meta["term:mode"] = NSNull() }
        try await setAppMeta(meta, in: pane)
    }

    func createApp(id: String, target: ToolData, meta: ToolData) async throws -> Any {
        guard let tab = tabs.values.first(where: { $0.panes[id] != nil }), let pane = tab.panes[id], pane.terminal != nil else {
            throw Self.failure("VDOM contexts require an open terminal.")
        }
        if target["newblock"] as? Bool == true {
            return try await client.rpc("createblock", ["tabid": tab.id, "blockdef": ["meta": meta], "focused": true,
                "magnified": target["magnified"] as? Bool ?? false])
        }
        let toolbar = target["toolbar"] as? ToolData
        let slot: AppSlot = toolbar?["toolbar"] as? Bool == true ? .toolbar : .inline
        let oldID = pane.apps[slot]?.id
        let result = try await client.rpc("createsubblock", ["parentblockid": id, "blockdef": ["meta": meta]])
        guard let ref = result as? String, ref.hasPrefix("block:") else { throw Self.failure("Missing app block.") }
        let childID = String(ref.dropFirst(6))
        var changes: ToolData = [slot.rawValue: childID]
        if slot == .inline { changes["term:mode"] = "vdom" }
        do {
            try await setAppMeta(changes, in: pane)
        } catch {
            // A failed read after setmeta may still mean the write succeeded.
            if let parent = try? await object("block:" + id),
               (parent["meta"] as? ToolData)?[slot.rawValue] as? String != childID {
                _ = try? await client.rpc("deletesubblock", ["blockid": childID])
            }
            throw error
        }
        if let height = toolbar?["height"] as? String, slot == .toolbar {
            pane.apps[slot]?.height = height
            pane.needsLayout = true
        }
        if let oldID { _ = try? await client.rpc("deletesubblock", ["blockid": oldID]) }
        return ref
    }
}
