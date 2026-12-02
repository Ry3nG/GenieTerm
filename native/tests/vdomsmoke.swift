// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import WebKit

@MainActor
func testVDOM(client: WaveClient) async throws {
    let route = "proc:" + UUID().uuidString.lowercased()
    let id = UUID().uuidString.lowercased()
    let previous = client.handleRequest
    var clicks = 0
    var fetchedStyle = false
    client.handleRequest = { command, data, target in
        guard target == route, let data = data as? ToolData else {
            if let previous { return try await previous(command, data, target) }
            throw WaveError("Unknown app test request.")
        }
        if command == "vdomurlrequest" {
            guard data["method"] as? String == "GET", data["url"] as? String == "/wave/global.css" else {
                throw WaveError("Invalid stylesheet request.")
            }
            fetchedStyle = true
            return ["statuscode": 200, "headers": ["Content-Type": "text/css"],
                    "body": Data("button{color:rgb(4,12,120)}".utf8).base64EncodedString()] as ToolData
        }
        guard command == "vdomrender", data["blockid"] as? String == id else { throw WaveError("Wrong app block.") }
        for event in data["events"] as? [ToolData] ?? [] where event["eventtype"] as? String == "onClick" {
            clicks += 1
        }
        let elements: [ToolData] = [
            ["tag": "button", "waveid": "button", "props": ["onClick": ["type": "func"]], "children": ["label"]],
            ["tag": "#text", "waveid": "label", "text": "Count \(clicks)"],
        ]
        return ["type": "backendupdate", "blockid": id, "opts": ["globalstyles": true],
                "transferelems": elements, "renderupdates": [["updatetype": "root", "vdomwaveid": "button"]]] as ToolData
    }
    client.registerRoute(route)
    defer { client.unregisterRoute(route); client.handleRequest = previous }
    let block: ToolData = ["oid": id, "meta": ["view": "vdom", "vdom:route": route, "vdom:persist": true]]
    let view = NativeVDomView(client: client, block: block, open: { _ in })
    defer { view.dispose() }
    view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
    func waitForButton(_ value: String) async throws -> WKWebView {
        let until = Date().addingTimeInterval(10)
        repeat {
            if let web = view.web,
               let label = try? await web.evaluateJavaScript("document.querySelector('button')?.innerText", in: nil, contentWorld: .defaultClient),
               label as? String == value { return web }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < until
        throw WaveError("VDOM did not render \(value). " + view.message)
    }
    let web = try await waitForButton("Count 0")
    _ = try await web.evaluateJavaScript("document.querySelector('button').click()", in: nil, contentWorld: .defaultClient)
    _ = try await waitForButton("Count 1")
    guard fetchedStyle, clicks == 1 else { throw WaveError("App style or interaction failed.") }
    print("VDOM render, scoped stylesheet and event round-trip passed.")
}

@MainActor
func testVDOMContexts(_ manager: WorkspaceManager, window: WorkspaceWindow) async throws {
    guard let tab = window.active, let pane = tab.focusedPane, let term = pane.terminal else {
        throw WaveError("Missing VDOM parent terminal.")
    }
    let client = manager.client
    let source = "proc:" + UUID().uuidString.lowercased()
    client.registerRoute(source)
    let previous = client.handleRequest
    var rendered = Set<String>()
    client.handleRequest = { command, data, route in
        if route == source, command == "vdomrender", let id = (data as? ToolData)?["blockid"] as? String {
            rendered.insert(id)
            return ["type": "backendupdate", "blockid": id] as ToolData
        }
        return try await previous?(command, data, route) ?? NSNull()
    }
    defer { client.handleRequest = previous; client.unregisterRoute(source) }
    func create(_ target: ToolData, persist: Bool = true) async throws -> String {
        let args: ToolData = ["target": target, "persist": persist, "_nativeSource": source]
        let result = try await manager.request("vdomcreatecontext", data: args, route: "feblock:" + pane.id)
        guard let ref = result as? String, ref.hasPrefix("block:") else { throw WaveError("Missing app ORef.") }
        return String(ref.dropFirst(6))
    }
    func links(_ parent: ToolData) -> String {
        let meta = parent["meta"] as? ToolData ?? [:]
        return "version=\(parent["version"] ?? "?") children=\(parent["subblockids"] ?? []) " +
            "inline=\(meta[AppSlot.inline.rawValue] ?? "-") toolbar=\(meta[AppSlot.toolbar.rawValue] ?? "-")"
    }
    func wait(_ message: String, _ test: () -> Bool) async throws {
        for _ in 0..<400 {
            if test() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let states = pane.apps.map { slot, app in
            "\(slot) rendered=\(rendered.contains(app.id)), loading=\(app.view.web?.isLoading == true), \(app.view.message)"
        }
        let stored = try? await manager.object("block:" + pane.id)
        throw WaveError("VDOM timed out: \(message). \(states.joined(separator: ", ")). " +
                        "Local \(links(pane.object)). Stored \(stored.map(links) ?? "unavailable").")
    }
    let count = tab.panes.count
    let separate = try await create(["newblock": true, "magnified": true])
    try await wait("magnified block") { tab.layout.visibleRoot?.blockID == separate && rendered.contains(separate) }
    _ = try await client.rpc("deleteblock", ["blockid": separate])
    try await wait("separate close") { tab.panes.count == count && pane.window === window }
    let toolbar = try await create(["toolbar": ["toolbar": true, "height": "3em"]])
    let inline = try await create([:], persist: false)
    try await wait("both children rendered") { rendered.isSuperset(of: [inline, toolbar]) }
    // Adding the toolbar resizes the shell while the inline context is being created.
    let stored = try await manager.object("block:" + pane.id)
    let meta = stored["meta"] as? ToolData ?? [:]
    guard Set(stored["subblockids"] as? [String] ?? []) == [inline, toolbar],
          meta[AppSlot.inline.rawValue] as? String == inline, meta[AppSlot.toolbar.rawValue] as? String == toolbar else {
        throw WaveError("Resizing the terminal lost app subblocks. \(links(stored))")
    }
    guard pane.apps[.toolbar]?.frame.height == 48, pane.inlineApp?.id == inline, term.window == nil,
          tab.panes.count == count else { throw WaveError("App subblocks changed the layout or hid the toolbar.") }
    pane.apps[.inline]?.action?(false)
    try await wait("switch to terminal") { term.window === window }
    pane.apps[.inline]?.action?(false)
    try await wait("switch to app") { term.window == nil }
    let wrongSource = "proc:" + UUID().uuidString.lowercased()
    let route = "feblock:" + inline
    _ = try await manager.request("vdomasyncinitiation", data: ["_nativeSource": source], route: route)
    if (try? await manager.request("vdomasyncinitiation", data: ["_nativeSource": wrongSource], route: route)) != nil {
        throw WaveError("Another process updated the app.")
    }
    let replacement = try await create([:], persist: false)
    let parent = try await manager.object("block:" + pane.id)
    guard Set(parent["subblockids"] as? [String] ?? []) == [toolbar, replacement] else {
        throw WaveError("Replacing one context must delete only that child.")
    }
    try await client.subscribed()
    client.unregisterRoute(source)
    try await wait("process exit") { pane.apps[.inline] == nil && term.window === window }
    guard pane.apps[.toolbar]?.id == toolbar else { throw WaveError("Persistent app lost.") }
    manager.removeApp(.toolbar, from: pane)
    await manager.reconcileApps(pane)
    guard pane.apps[.toolbar]?.id == toolbar else { throw WaveError("Persistent app did not restore.") }
    try await client.subscribed()
    _ = try await client.rpc("deletesubblock", ["blockid": toolbar])
    try await wait("external child close") { pane.apps.isEmpty && pane.meta[AppSlot.toolbar.rawValue] == nil }
    print("VDOM separate, inline and toolbar contexts passed ownership, replacement, process exit and restore.")
}
