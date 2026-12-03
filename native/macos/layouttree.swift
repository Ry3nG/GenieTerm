// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

// The Go layout object stores the same tree as the web client. Leaf IDs must
// survive resizes, focus changes and splits because CLI block indexes use them.
final class PaneNode {
    var id = UUID().uuidString.lowercased()
    var size = 10.0
    var sideBySide = true
    var blockID: String?
    var children = [PaneNode]()

    init(blockID: String) { self.blockID = blockID }

    init(_ data: [String: Any]) {
        id = data["id"] as? String ?? id
        size = max(0.001, data["size"] as? Double ?? size)
        sideBySide = data["flexDirection"] as? String != "column"
        blockID = (data["data"] as? [String: Any])?["blockId"] as? String
        children = (data["children"] as? [[String: Any]] ?? []).map(PaneNode.init)
    }

    var json: [String: Any] {
        var object: [String: Any] = ["id": id, "size": size, "flexDirection": sideBySide ? "row" : "column"]
        if let blockID { object["data"] = ["blockId": blockID] }
        else { object["children"] = children.map(\.json) }
        return object
    }

    var leaves: [PaneNode] { blockID != nil ? [self] : children.flatMap(\.leaves) }

    func prune(keeping allowed: inout Set<String>) -> PaneNode? {
        if let blockID { return allowed.remove(blockID) == nil ? nil : self }
        children = children.compactMap { $0.prune(keeping: &allowed) }
        if children.count > 1 { return self }
        children.first?.size = size
        return children.first
    }

    func split(with leaf: PaneNode, horizontal: Bool, before: Bool) {
        let old = PaneNode(json)
        old.size = leaf.size
        id = UUID().uuidString.lowercased()
        sideBySide = horizontal
        blockID = nil
        children = before ? [leaf, old] : [old, leaf]
    }

    func insert(_ leaf: PaneNode, path: ArraySlice<Int>) {
        guard let index = path.first else { return }
        if blockID != nil { split(with: leaf, horizontal: sideBySide, before: index == 0); return }
        if path.count > 1 && children.indices.contains(index) {
            children[index].insert(leaf, path: path.dropFirst())
        } else {
            children.insert(leaf, at: min(children.count, max(0, index)))
        }
    }
}

final class PaneLayout {
    private(set) var root: PaneNode?
    var focusedID: String?
    var zoomedID: String?
    var visibleRoot: PaneNode? { leaves.first { $0.id == zoomedID } ?? root }
    var leaves: [PaneNode] { root?.leaves ?? [] }
    var focused: PaneNode? { leaves.first { $0.id == focusedID } ?? leaves.first }

    init(_ state: [String: Any]) {
        if let node = state["rootnode"] as? [String: Any] { root = PaneNode(node) }
        focusedID = state["focusednodeid"] as? String
        zoomedID = state["magnifiednodeid"] as? String
    }

    func reconcile(actions: [[String: Any]], blocks: [String]) {
        for action in actions {
            let kind = action["actiontype"] as? String
            if kind == "clear" { root = nil; continue }
            guard let id = action["blockid"] as? String, blocks.contains(id) else { continue }
            let target = leaves.first { $0.blockID == action["targetblockid"] as? String }
            let node = PaneNode(blockID: id)
            if let size = action["nodesize"] as? Double { node.size = max(0.001, size) }
            if leaves.contains(where: { $0.blockID == id }) { continue }
            if kind == "replace", let target {
                target.blockID = id
                node.id = target.id
            } else if let root, kind == "insertatindex", let path = action["indexarr"] as? [Int] {
                root.insert(node, path: path[...])
            } else if let selected = target ?? focused {
                selected.split(with: node, horizontal: kind != "splitvertical",
                               before: action["position"] as? String == "before")
            } else {
                root = node
            }
            if action["focused"] as? Bool == true { focusedID = node.id; zoomedID = nil }
            if action["magnified"] as? Bool == true { focusedID = node.id; zoomedID = node.id }
        }
        // A crash between CreateBlock and QueueLayoutAction can leave a valid
        // block with no node. Keep it reachable and remove references to deleted blocks.
        var missing = Set(blocks)
        root = root?.prune(keeping: &missing)
        for id in blocks where missing.contains(id) {
            let node = PaneNode(blockID: id)
            if let target = focused { target.split(with: node, horizontal: true, before: false) }
            else { root = node }
        }
        focusedID = focused?.id
        if !leaves.contains(where: { $0.id == zoomedID }) { zoomedID = nil }
    }

    func write(into object: inout [String: Any]) {
        object["rootnode"] = root?.json
        object["focusednodeid"] = focusedID
        object["magnifiednodeid"] = zoomedID
        object["leaforder"] = leaves.compactMap { node -> [String: String]? in
            node.blockID.map { ["nodeid": node.id, "blockid": $0] }
        }
        object["pendingbackendactions"] = nil
    }

    func move(_ id: String, to targetID: String, position: String) {
        guard id != targetID, let source = leaves.first(where: { $0.blockID == id }),
              let target = leaves.first(where: { $0.blockID == targetID }) else { return }
        focusedID = source.id
        zoomedID = nil
        if position == "center" {
            swap(&source.blockID, &target.blockID)
            swap(&source.id, &target.id)
        } else {
            var remaining = Set(leaves.compactMap(\.blockID))
            remaining.remove(id)
            root = root?.prune(keeping: &remaining)
            target.split(with: source, horizontal: position == "left" || position == "right",
                         before: position == "left" || position == "up")
        }
    }
}

final class PaneSplit: NSSplitView, NSSplitViewDelegate {
    override var isFlipped: Bool { true }
    private var gap: CGFloat = 3
    override var dividerThickness: CGFloat { gap }
    override var dividerColor: NSColor { Chrome.canvas }

    func setGap(_ value: CGFloat) {
        if gap != value {
            gap = value
            adjustSubviews()
            needsDisplay = true
        }
        for case let split as PaneSplit in subviews { split.setGap(value) }
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                   ofDividerAt index: Int) -> NSRect {
        let extra = max(0, (6 - gap) / 2)
        return drawn.insetBy(dx: isVertical ? -extra : 0, dy: isVertical ? 0 : -extra)
    }

    private func minPaneExtent(for splitView: NSSplitView) -> CGFloat {
        let preferred: CGFloat = isVertical ? 120 : 80
        let total = isVertical ? splitView.bounds.width : splitView.bounds.height
        let count = CGFloat(max(1, splitView.arrangedSubviews.count))
        let available = max(0, total - (count - 1) * dividerThickness)
        return min(preferred, floor(available / (count * 2)))
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMinimumPosition + minPaneExtent(for: splitView)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMaximumPosition - minPaneExtent(for: splitView)
    }
    let node: PaneNode
    let changed: () -> Void

    init(node: PaneNode, changed: @escaping () -> Void) {
        self.node = node
        self.changed = changed
        super.init(frame: .zero)
        isVertical = node.sideBySide
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    // Programmatic resizes preserve the ratios. Only a divider drag writes new ones.
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let views = arrangedSubviews
        guard !views.isEmpty else { return }
        // AppKit may request layout while an old split is being dismantled.
        // Cover its bounds without touching the saved proportions.
        let aligned = views.count == node.children.count
        let total = aligned ? node.children.reduce(0) { $0 + $1.size } : Double(views.count)
        let length = isVertical ? bounds.width : bounds.height
        let free = max(0, length - CGFloat(views.count - 1) * dividerThickness)
        var start: CGFloat = 0
        for (index, child) in views.enumerated() {
            let weight = aligned ? node.children[index].size : 1
            let extent = index == views.count - 1 ? max(0, length - start) :
                floor(free * CGFloat(weight / total))
            child.frame = isVertical ? NSRect(x: start, y: 0, width: extent, height: bounds.height) :
                NSRect(x: 0, y: start, width: bounds.width, height: extent)
            start += extent + dividerThickness
        }
    }

    override func mouseDown(with event: NSEvent) {
        let views = arrangedSubviews
        if event.clickCount == 2, views.count == node.children.count, views.count > 1 {
            for item in node.children { item.size = 10.0 }
            adjustSubviews()
            changed()
            return
        }
        let before = views.map { isVertical ? $0.frame.width : $0.frame.height }
        super.mouseDown(with: event)
        let afterViews = arrangedSubviews
        guard afterViews.count == node.children.count else { return }
        let after = afterViews.map { isVertical ? $0.frame.width : $0.frame.height }
        guard before.count != after.count || zip(before, after).contains(where: { abs($0 - $1) >= 0.5 }) else { return }
        for (extent, item) in zip(after, node.children) {
            item.size = max(1, Double(extent))
        }
        changed()
    }
}
