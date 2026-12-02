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
